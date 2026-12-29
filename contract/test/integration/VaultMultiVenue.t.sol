// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Test.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import "../../src/vault/AdaptiveLPVault.sol";
import "../../src/adapters/UniswapV2Adapter.sol";
import "../../src/adapters/UniswapV3Adapter.sol";
import "../../src/risk/V2Valuator.sol";
import "../../src/risk/V3Valuator.sol";
import "../../src/vault/RedemptionManager.sol";
import "../../src/interfaces/ICoreInterfaces.sol";
import "../mocks/MockTokens.sol";
import "../mocks/MockOracles.sol";
import "../mocks/MockUniswapV2.sol";
import "../mocks/MockUniswapV3.sol";
import "../base/VaultTestHelper.sol";
import "../base/VenueTestHelper.sol";

contract VaultMultiVenueIntegrationTest is Test, VaultTestHelper, VenueTestHelper {
    MockERC20 public token0;
    MockERC20 public token1;
    AdaptiveLPVault public vault;
    MockPriceOracle public oracle;
    V2Valuator public valuatorV2;
    V3Valuator public valuatorV3;

    MockUniswapV2Pair public pairV2;
    MockUniswapV2Router public routerV2;
    UniswapV2Adapter public adapterV2;

    MockUniswapV3Pool public poolV3Low;
    MockNonfungiblePositionManager public positionManagerV3Low;
    UniswapV3Adapter public adapterV3Low;

    RedemptionManager public redemptionManager;

    address public alice = makeAddr("alice");
    address public bob = makeAddr("bob");

    uint8 public decimals0 = 18;
    uint8 public decimals1 = 6;
    uint24 public fee = 500;
    int24 public tickLower = -600;
    int24 public tickUpper = 600;
    uint32 public twapWindow = 1800;

    uint256 internal constant V2_AMOUNT0 = 6 ether;
    uint256 internal constant V2_AMOUNT1 = 12e6;
    uint256 internal constant V2_LIQUIDITY = 3 ether;
    uint256 internal constant V3_AMOUNT0 = 4 ether;
    uint256 internal constant V3_AMOUNT1 = 8e6;

    function setUp() public {
        token0 = new MockERC20("token0", "T0", decimals0);
        token1 = new MockERC20("token1", "T1", decimals1);

        vault = new AdaptiveLPVault(
            "Adaptive LP Vault", "ALPV",
            address(token0), address(token1),
            decimals0, decimals1
        );

        oracle = new MockPriceOracle();
        _configureMirroredPriceOracles(vault, oracle);
        oracle.setPrices(1e18, 1e18);

        // deploy V2 venue
        pairV2 = new MockUniswapV2Pair(address(token0), address(token1));
        routerV2 = new MockUniswapV2Router(pairV2);
        adapterV2 = new UniswapV2Adapter(
            address(vault),
            address(token0),
            address(token1),
            address(routerV2),
            address(pairV2)
        );

        // deploy V3 low venue
        poolV3Low = new MockUniswapV3Pool(address(token0), address(token1), fee);
        poolV3Low.setSlot0FromTick(0);
        positionManagerV3Low = new MockNonfungiblePositionManager();
        adapterV3Low = new UniswapV3Adapter(
            address(vault),
            address(token0),
            address(token1),
            address(positionManagerV3Low),
            address(poolV3Low),
            tickLower,
            tickUpper
        );

        vault.setVenue(V2_VENUE_ID, address(adapterV2), V2_LABEL, true);
        vault.setVenue(V3_LOW_VENUE_ID, address(adapterV3Low), V3_LOW_LABEL, true);

        poolV3Low.setTwapTick(0);
        vm.warp(block.timestamp + twapWindow);
        valuatorV2 = new V2Valuator(address(adapterV2));
        valuatorV3 = new V3Valuator(address(adapterV3Low), twapWindow);
        vault.setVenueValuator(V2_VENUE_ID, address(valuatorV2));
        vault.setVenueValuator(V3_LOW_VENUE_ID, address(valuatorV3));

        redemptionManager = new RedemptionManager(address(vault));
        vault.setRedemptionManager(address(redemptionManager));
    }

    /// @notice Returns only the lifecycle status from the public request getter.
    function _getRedeemRequestStatus(uint256 requestId) internal view returns (RedemptionManager.RedeemRequestStatus status) {
        (,,,,,, status) = redemptionManager.redeemRequests(requestId);
    }

    /// @dev Mock liquidity of 11 (V2) and 10 (V3) sets the threshold at 2e18 shares.
    function _seedV2AndV3WithSmallLiquidity() internal {
        _mintAndDeposit(token0, token1, vault, alice, 10 ether, 10e6);

        uint256 v2Amount0 = 6 ether;
        uint256 v2Amount1 = 6e6;
        uint256 v3Amount0 = 4 ether;
        uint256 v3Amount1 = 4e6;

        _deployVaultToV2(vault, routerV2, V2_VENUE_ID, v2Amount0, v2Amount1, v2Amount0, v2Amount1, 11);
        pairV2.setReserves(uint112(v2Amount0), uint112(v2Amount1));

        // Use fixed V3 liquidity to test rounding boundaries.
        (uint256 poolAmount0, uint256 poolAmount1) = _mapPoolAmounts(token0, token1, v3Amount0, v3Amount1);
        positionManagerV3Low.setNextMintResult(10, poolAmount0, poolAmount1);
        vault.deployToVenue(
            V3_LOW_VENUE_ID,
            v3Amount0,
            v3Amount1,
            _defaultV3Params(tickLower, tickUpper)
        );

        assertEq(vault.totalSupply(), 20 ether);
        assertEq(vault.venueLiquidity(V2_VENUE_ID), 11);
        assertEq(vault.venueLiquidity(V3_LOW_VENUE_ID), 10);
    }

    /// @dev Deploys Alice's entire deposit across V2 and V3.
    function _seedV2AndV3() internal returns (uint256 aliceShares, uint256 v3Liquidity) {
        aliceShares = _mintAndDeposit(token0, token1, vault, alice, 10 ether, 20e6);

        _deployVaultToV2(vault, routerV2, V2_VENUE_ID, V2_AMOUNT0, V2_AMOUNT1, V2_AMOUNT0, V2_AMOUNT1, V2_LIQUIDITY);

        v3Liquidity = _deployVaultToV3(
            vault, token0, token1,
            poolV3Low, positionManagerV3Low,
            V3_LOW_VENUE_ID,
            tickLower, tickUpper,
            V3_AMOUNT0, V3_AMOUNT1
        );
    }

    /// @dev Checks venue registration, ordering, and configuration.
    function _assertVenue(
        uint256 index,
        uint256 venueId,
        address expectedAdapter,
        bytes32 expectedLabel
    ) internal view {
        assertTrue(vault.venueRegistered(venueId));
        assertEq(vault.venueIds(index), venueId);

        (IVenueAdapter adapter, bool enabled, bytes32 label) = vault.venues(venueId);

        assertEq(address(adapter), expectedAdapter);
        assertTrue(enabled);
        assertEq(label, expectedLabel);
    }

    /// @dev Approves share transfers and queues a redemption as the owner.
    function _queueRedeem(
        address owner,
        address receiver,
        uint256 shares,
        uint256 deadline
    ) internal returns (uint256 requestId) {
        vm.startPrank(owner);
        vault.approve(address(redemptionManager), shares);
        requestId = redemptionManager.requestRedeem(shares, receiver, deadline);
        vm.stopPrank();
    }

    /// @dev Builds withdrawal parameters for V2 and V3 Low.
    function _v2V3WithdrawalParams(
        uint256 deadline
    ) internal view returns (VenueWithdrawalParams[] memory params) {
        params = new VenueWithdrawalParams[](2);

        params[0] = VenueWithdrawalParams(
            V2_VENUE_ID,
            ""
        );

        params[1] = VenueWithdrawalParams(
            V3_LOW_VENUE_ID,
            _v3Params(0, 0, deadline, tickLower, tickUpper)
        );
    }

    /// @notice Verifies the full Uniswap venue set uses one V2 adapter plus one V3 adapter per fee tier.
    function test_SetVenue_RegistersFullUniswapVenueSet() public {
        // deploy V3 mid venue
        MockUniswapV3Pool poolV3Mid = new MockUniswapV3Pool(address(token0), address(token1), 3000);
        MockNonfungiblePositionManager positionManagerV3Mid = new MockNonfungiblePositionManager();
        UniswapV3Adapter adapterV3Mid = new UniswapV3Adapter(
            address(vault),
            address(token0),
            address(token1),
            address(positionManagerV3Mid),
            address(poolV3Mid),
            tickLower,
            tickUpper
        );
        // deploy V3 high venue
        MockUniswapV3Pool poolV3High = new MockUniswapV3Pool(address(token0), address(token1), 10000);
        MockNonfungiblePositionManager positionManagerV3High = new MockNonfungiblePositionManager();
        UniswapV3Adapter adapterV3High = new UniswapV3Adapter(
            address(vault),
            address(token0),
            address(token1),
            address(positionManagerV3High),
            address(poolV3High),
            tickLower,
            tickUpper
        );
        vault.setVenue(V3_MID_VENUE_ID, address(adapterV3Mid), V3_MID_LABEL, true);
        vault.setVenue(V3_HIGH_VENUE_ID, address(adapterV3High), V3_HIGH_LABEL, true);

        assertEq(vault.venueCount(), 4);

        _assertVenue(0, V2_VENUE_ID, address(adapterV2), V2_LABEL);
        _assertVenue(1, V3_LOW_VENUE_ID, address(adapterV3Low), V3_LOW_LABEL);
        _assertVenue(2, V3_MID_VENUE_ID, address(adapterV3Mid), V3_MID_LABEL);
        _assertVenue(3, V3_HIGH_VENUE_ID, address(adapterV3High), V3_HIGH_LABEL);
    }

    function test_SetVenue_RevertsWhenVenueHasActiveLiquidity() public {
        _mintAndDeposit(token0, token1, vault, alice, 10 ether, 20e6);

        uint256 v2Amount0 = 6 ether;
        uint256 v2Amount1 = 12e6;
        uint256 v2Liquidity = 3 ether;
        _deployVaultToV2(vault, routerV2, V2_VENUE_ID, v2Amount0, v2Amount1, v2Amount0, v2Amount1, v2Liquidity);
        assertTrue(adapterV2.hasPosition());

        MockUniswapV2Pair newPair = new MockUniswapV2Pair(address(token0), address(token1));
        MockUniswapV2Router newRouter = new MockUniswapV2Router(newPair);
        UniswapV2Adapter newAdapter = new UniswapV2Adapter(
            address(vault),
            address(token0),
            address(token1),
            address(newRouter),
            address(newPair)
        );
        vm.expectRevert(AdaptiveLPVault.ActivePositionExists.selector);
        vault.setVenue(V2_VENUE_ID, address(newAdapter), bytes32("V2_NEW"), true);
    }

    /// @notice Verifies a disabled inactive venue and its configuration can be removed.
    function test_RemoveVenue_RemovesDisabledInactiveVenue() public {
        // setUp registers [V2, V3_LOW].
        assertEq(vault.venueCount(), 2);
        assertEq(vault.venueIds(0), V2_VENUE_ID);
        assertEq(vault.venueIds(1), V3_LOW_VENUE_ID);

        // A venue must be disabled before removal.
        vault.setVenue(V2_VENUE_ID, address(adapterV2), V2_LABEL, false);
        vault.removeVenue(V2_VENUE_ID);

        // V2 registry and associated configuration are cleared.
        assertFalse(vault.venueRegistered(V2_VENUE_ID));
        assertEq(vault.venueLiquidity(V2_VENUE_ID), 0);
        assertEq(address(vault.venueValuators(V2_VENUE_ID)), address(0));
        (IVenueAdapter removedAdapter,bool removedEnabled, bytes32 removedLabel) = vault.venues(V2_VENUE_ID);
        assertEq(address(removedAdapter), address(0));
        assertFalse(removedEnabled);
        assertEq(removedLabel, bytes32(0));

        // Swap-and-pop moves V3_LOW into the removed V2 slot.
        assertEq(vault.venueCount(), 1);
        assertEq(vault.venueIds(0), V3_LOW_VENUE_ID);
        // The remaining venue is unaffected.
        assertTrue(vault.venueRegistered(V3_LOW_VENUE_ID));
        assertEq(address(vault.venueValuators(V3_LOW_VENUE_ID)), address(valuatorV3));
    }

    function test_DeployToVenue_TracksPerVenueLiquidity() public {
        _mintAndDeposit(token0, token1, vault, alice, 10 ether, 20e6);

        uint256 v2Amount0 = 6 ether;
        uint256 v2Amount1 = 12e6;
        uint256 v2Liquidity = 3 ether;

        uint256 v3Amount0 = 4 ether;
        uint256 v3Amount1 = 8e6;

        _deployVaultToV2(vault, routerV2, V2_VENUE_ID, v2Amount0, v2Amount1, v2Amount0, v2Amount1, v2Liquidity);
        uint256 v3Liquidity = _deployVaultToV3(vault, token0, token1, poolV3Low, positionManagerV3Low,
                                    V3_LOW_VENUE_ID, tickLower, tickUpper, v3Amount0, v3Amount1);

        assertEq(vault.venueLiquidity(V2_VENUE_ID), v2Liquidity);
        assertEq(vault.venueLiquidity(V3_LOW_VENUE_ID), v3Liquidity);

        assertEq(token0.balanceOf(address(vault)), 0);
        assertEq(token1.balanceOf(address(vault)), 0);
        assertEq(token0.balanceOf(address(pairV2)), v2Amount0);
        assertEq(token1.balanceOf(address(pairV2)), v2Amount1);
        assertEq(token0.balanceOf(address(positionManagerV3Low)), v3Amount0);
        assertEq(token1.balanceOf(address(positionManagerV3Low)), v3Amount1);
    }

    function test_DeployToVenue_RevertsWhenVenueDisabled() public {
        vault.setVenue(V2_VENUE_ID, address(adapterV2), V2_LABEL, false);

        _mintAndDeposit(token0, token1, vault, alice, 10 ether, 20e6);

        vm.expectRevert(AdaptiveLPVault.VenueDisabled.selector);
        vault.deployToVenue(V2_VENUE_ID, 1 ether, 2e6, "");
    }

    function test_DeployToVenue_RevertsWhenVenueNotSet() public {
        uint256 unknownVenueId = 999;
        _mintAndDeposit(token0, token1, vault, alice, 10 ether, 20e6);

        vm.expectRevert(AdaptiveLPVault.VenueNotSet.selector);
        vault.deployToVenue(unknownVenueId, 1 ether, 2e6, "");
    }

    function test_WithdrawFromVenue_TracksPerVenueLiquidity() public {
        (, uint256 v3Liquidity) = _seedV2AndV3();

        routerV2.setNextRemoveLiquidityResult(V2_AMOUNT0, V2_AMOUNT1);
        (uint256 actual0, uint256 actual1) = vault.withdrawFromVenue(V2_VENUE_ID, V2_LIQUIDITY, "");

        assertEq(actual0, V2_AMOUNT0);
        assertEq(actual1, V2_AMOUNT1);

        assertEq(vault.venueLiquidity(V2_VENUE_ID), 0);
        assertEq(vault.venueLiquidity(V3_LOW_VENUE_ID), v3Liquidity);

        assertEq(token0.balanceOf(address(vault)), V2_AMOUNT0);
        assertEq(token1.balanceOf(address(vault)), V2_AMOUNT1);
    }

    /// @notice Pausing blocks new redemption requests.
    function test_AsyncRedeem_RejectsNewRequestWhenPaused() public {
        (uint256 shares,) = _seedV2AndV3();

        pairV2.setReserves(uint112(V2_AMOUNT0), uint112(V2_AMOUNT1));

        vault.pause();

        vm.startPrank(alice);
        vault.approve(address(redemptionManager), shares);

        vm.expectRevert(Pausable.EnforcedPause.selector);
        redemptionManager.requestRedeem(shares, alice, block.timestamp + 1 hours);
        vm.stopPrank();
    }

    /// @notice Rejects settlement attempts from unauthorized callers.
    function test_AsyncRedeem_RevertsForUnauthorizedCaller() public {
        VenueWithdrawalParams[] memory params = _emptyWithdrawalParams();

        vm.startPrank(bob);
        vm.expectRevert(RedemptionManager.NotOwnerOrKeeper.selector);
        redemptionManager.processNextRedeemRequest(params);
        vm.stopPrank();
    }

    /// @notice Rejects settlement when a nonempty venue has no withdrawal parameters.
    function test_AsyncRedeem_RevertsWhenWithdrawalParamsMissing() public {
        (uint256 shares,) = _seedV2AndV3();
        pairV2.setReserves(uint112(V2_AMOUNT0), uint112(V2_AMOUNT1));
        uint256 deadline = block.timestamp + 1 hours;
        uint256 requestId = _queueRedeem(alice, alice, shares, deadline);

        VenueWithdrawalParams[] memory params = _emptyWithdrawalParams();
        vm.expectRevert(
            abi.encodeWithSelector(
                RedemptionManager.MissingWithdrawalParams.selector,
                V2_VENUE_ID
            )
        );

        redemptionManager.processNextRedeemRequest(params);

        assertEq(redemptionManager.redeemQueueHead(), requestId);
    }

    /// @notice Rejects dust requests and accepts the exact minimum.
    function test_AsyncRedeem_RejectsDustBeforeEscrowAndAcceptsExactMinimum() public {
        _seedV2AndV3WithSmallLiquidity();

        uint256 deadline = block.timestamp + 1 hours;

        vm.startPrank(alice);
        vault.approve(address(redemptionManager), type(uint256).max);

        // Just below the threshold, only V3 rounds to zero.
        vm.expectRevert(RedemptionManager.RedeemLiquidityTooSmall.selector);
        redemptionManager.requestRedeem(2 ether - 1, alice, deadline);

        // At the threshold both venues contribute one unit.
        uint256 requestId = redemptionManager.requestRedeem(2 ether, alice, deadline);

        vm.stopPrank();

        assertEq(redemptionManager.redeemQueueHead(), requestId);
        assertEq(redemptionManager.totalPendingRedeemShares(), 2 ether);
        assertEq(vault.balanceOf(address(redemptionManager)), 2 ether);
    }

    /// @notice A paused vault blocks settlement but allows cancellation.
    function test_AsyncRedeem_AllowsCancellationWhenPaused() public {
        (uint256 shares,) = _seedV2AndV3();

        pairV2.setReserves(uint112(V2_AMOUNT0), uint112(V2_AMOUNT1));

        uint256 deadline = block.timestamp + 1 hours;
        uint256 id = _queueRedeem(alice, bob, shares, deadline);

        VenueWithdrawalParams[] memory params = _v2V3WithdrawalParams(deadline);

        vault.pause();

        vm.expectRevert(Pausable.EnforcedPause.selector);
        redemptionManager.processNextRedeemRequest(params);

        vm.prank(alice);
        redemptionManager.cancelRedeemRequest(id);

        assertEq(vault.balanceOf(alice), shares);
        assertEq(redemptionManager.redeemQueueHead(), 0);
    }

    /// @notice Anyone can expire an overdue request even while paused.
    function test_AsyncRedeem_ExpiresPendingRequest() public {
        (uint256 shares,) = _seedV2AndV3();

        pairV2.setReserves(uint112(V2_AMOUNT0), uint112(V2_AMOUNT1));
        uint256 deadline = block.timestamp + 1 hours;
        uint256 id = _queueRedeem(alice, bob, shares, deadline);

        vault.pause();

        vm.warp(deadline + 1);

        vm.prank(bob);
        redemptionManager.expireRedeemRequest(id);
                
        assertEq(vault.balanceOf(alice), shares);
        assertEq(redemptionManager.redeemQueueHead(), 0);
        assertEq(uint256(_getRedeemRequestStatus(id)), uint256(RedemptionManager.RedeemRequestStatus.EXPIRED));
    }

    /// @notice Verifies that an invalid queue head is refunded without blocking the next request.
    function test_AsyncRedeem_RefundsNewlyInvalidHeadAndPreservesNextRequest() public {
        _seedV2AndV3WithSmallLiquidity();

        uint256 deadline = block.timestamp + 1 hours;

        vm.prank(alice);
        vault.transfer(bob, 6 ether);
        uint256 aliceSharesBefore = vault.balanceOf(alice);

        uint256 aliceId = _queueRedeem(alice, bob, 2 ether, deadline);
        uint256 bobId = _queueRedeem(bob, bob, 6 ether, deadline);

        // Reduce V2 liquidity from 11 to 9.
        routerV2.setNextRemoveLiquidityResult(1 ether, 1e6);
        vault.withdrawFromVenue(V2_VENUE_ID, 2, "");

        assertEq(vault.venueLiquidity(V2_VENUE_ID), 9);

        // Alice's V2 allocation rounds to zero.
        redemptionManager.processNextRedeemRequest(_v2V3WithdrawalParams(deadline));

        assertEq(vault.balanceOf(alice), aliceSharesBefore);
        assertEq(vault.balanceOf(address(redemptionManager)), 6 ether);
        assertEq(redemptionManager.totalPendingRedeemShares(), 6 ether);
        assertEq(vault.totalSupply(), 20 ether);
        assertEq(uint256(_getRedeemRequestStatus(aliceId)), uint256(RedemptionManager.RedeemRequestStatus.REFUNDED));

        // Bob becomes the new queue head.
        (,,,, uint256 previousId,,) = redemptionManager.redeemRequests(bobId);
        assertEq(previousId, 0);
        assertEq(redemptionManager.redeemQueueHead(), bobId);

        // Bob's request can settle after Alice's refund.
        routerV2.setNextRemoveLiquidityResult(1 ether, 1e6);
        (uint256 pool0, uint256 pool1) = _mapPoolAmounts(token0, token1, 1 ether, 1e6);
        positionManagerV3Low.setNextDecreaseResult(pool0, pool1);

        redemptionManager.processNextRedeemRequest(_v2V3WithdrawalParams(deadline));

        assertEq(uint256(_getRedeemRequestStatus(bobId)), uint256(RedemptionManager.RedeemRequestStatus.PROCESSED));
        assertEq(redemptionManager.redeemQueueHead(), 0);
        assertEq(vault.balanceOf(address(redemptionManager)), 0);

        // Prevent double refunds.
        vm.startPrank(alice);
        vm.expectRevert(RedemptionManager.RedeemRequestNotPending.selector);
        redemptionManager.cancelRedeemRequest(aliceId);
        vm.stopPrank();
    }

    /// @notice A failed V3 withdrawal rolls back V2 and leaves the request retryable.
    function test_AsyncRedeem_RollsBackWhenSecondVenueFails() public {
        (uint256 shares,) = _seedV2AndV3();
        pairV2.setReserves(uint112(V2_AMOUNT0), uint112(V2_AMOUNT1));

        uint256 deadline = block.timestamp + 1 hours;
        uint256 id = _queueRedeem(alice, alice, shares, deadline);
        uint256 lpBefore = pairV2.balanceOf(address(adapterV2));

        routerV2.setNextRemoveLiquidityResult(1 ether, 1e6);
        (uint256 pool0, uint256 pool1) = _mapPoolAmounts(token0, token1, 1 ether, 1e6);
        positionManagerV3Low.setNextDecreaseResult(pool0, pool1);

        VenueWithdrawalParams[] memory params = _v2V3WithdrawalParams(deadline);

        // Force V3 to revert after the V2 withdrawal.
        params[1].params = _v3Params(0, 0, deadline, tickLower, tickLower);

        vm.expectRevert(UniswapV3Adapter.InvalidTicks.selector);
        redemptionManager.processNextRedeemRequest(params);

        assertEq(pairV2.balanceOf(address(adapterV2)), lpBefore);
        assertEq(vault.venueLiquidity(V2_VENUE_ID), V2_LIQUIDITY);
        assertEq(vault.balanceOf(address(redemptionManager)), shares);
        assertEq(redemptionManager.redeemQueueHead(), id);
        assertFalse(redemptionManager.isProcessing());
        assertEq(uint256(_getRedeemRequestStatus(id)), uint256(RedemptionManager.RedeemRequestStatus.PENDING));

        // Retry the same request with a valid V3 range.
        redemptionManager.processNextRedeemRequest(_v2V3WithdrawalParams(deadline));

        assertEq(token0.balanceOf(alice), 2 ether);
        assertEq(token1.balanceOf(alice), 2e6);
        assertEq(redemptionManager.redeemQueueHead(), 0);
    }

    /// @notice Verifies that each venue rounds its withdrawal independently.
    function test_AsyncRedeem_SettlesWithRoundingDust() public {
        uint256 userAmount0 = 10 ether;
        uint256 userAmount1 = 20e6;

        uint256 v2Amount0 = 12 ether;
        uint256 v2Amount1 = 24e6;
        uint256 v2Liquidity = 7;

        uint256 v3Amount0 = 8 ether;
        uint256 v3Amount1 = 16e6;

        // Alice and Bob own nearly equal portions; locked initial shares make Alice's ratio slightly below 50%.
        uint256 aliceShares = _mintAndDeposit(token0, token1, vault, alice, userAmount0, userAmount1);
        _mintAndDeposit(token0, token1, vault, bob, userAmount0, userAmount1);

        _deployVaultToV2(vault, routerV2, V2_VENUE_ID, v2Amount0, v2Amount1, v2Amount0, v2Amount1, v2Liquidity);
        uint256 v3Liquidity = _deployVaultToV3(vault, token0, token1, poolV3Low, positionManagerV3Low,
                            V3_LOW_VENUE_ID, tickLower, tickUpper, v3Amount0, v3Amount1);
        pairV2.setReserves(uint112(v2Amount0), uint112(v2Amount1));
        assertEq(token0.balanceOf(address(vault)), 0);
        assertEq(token1.balanceOf(address(vault)), 0);

        uint256 deadline = block.timestamp + 1 hours;

        uint256 requestId = _queueRedeem(alice, alice, aliceShares, deadline);

        uint256 supply = vault.totalSupply();
        uint256 v2LiquidityToWithdraw = v2Liquidity * aliceShares / supply;
        uint256 v3LiquidityToWithdraw = v3Liquidity * aliceShares / supply;

        // 7 multiplied by Alice's slightly-less-than-half share ratio rounds down to 3.
        assertEq(v2LiquidityToWithdraw, 3);
        assertGt(v3LiquidityToWithdraw, 0);

        uint256 expectedV2Amount0 = v2Amount0 * v2LiquidityToWithdraw / v2Liquidity;
        uint256 expectedV2Amount1 = v2Amount1 * v2LiquidityToWithdraw / v2Liquidity;
        uint256 expectedV3Amount0 = v3Amount0 * v3LiquidityToWithdraw / v3Liquidity;
        uint256 expectedV3Amount1 = v3Amount1 * v3LiquidityToWithdraw / v3Liquidity;

        routerV2.setNextRemoveLiquidityResult(expectedV2Amount0, expectedV2Amount1);

        (uint256 poolAmount0, uint256 poolAmount1) = _mapPoolAmounts(token0, token1, expectedV3Amount0, expectedV3Amount1);
        positionManagerV3Low.setNextDecreaseResult(poolAmount0, poolAmount1);
        (uint256 amount0Out, uint256 amount1Out) = redemptionManager.processNextRedeemRequest(_v2V3WithdrawalParams(deadline));

        // Sum the amounts returned by both venues.
        assertEq(amount0Out, expectedV2Amount0 + expectedV3Amount0);
        assertEq(amount1Out, expectedV2Amount1 + expectedV3Amount1);

        assertEq(token0.balanceOf(alice), amount0Out);
        assertEq(token1.balanceOf(alice), amount1Out);
        assertEq(vault.balanceOf(alice), 0);

        // The V2 dust stays in the active V2 position rather than being overpaid.
        assertEq(vault.venueLiquidity(V2_VENUE_ID), v2Liquidity - v2LiquidityToWithdraw);
        assertEq(vault.venueLiquidity(V3_LOW_VENUE_ID), v3Liquidity - v3LiquidityToWithdraw);
        assertEq(uint256(_getRedeemRequestStatus(requestId)), uint256(RedemptionManager.RedeemRequestStatus.PROCESSED));
    }

    /// @notice Verifies that the keeper can settle a redemption across two V3 venues.
    function test_AsyncRedeem_SettlesAcrossMultipleV3Venues() public {
        uint256 userAmount0 = 10 ether;
        uint256 userAmount1 = 20e6;

        uint256 v3LowAmount0 = 8 ether;
        uint256 v3LowAmount1 = 16e6;
        uint256 v3MidAmount0 = 12 ether;
        uint256 v3MidAmount1 = 24e6;

        // Add an independent V3 0.30% venue for this test only.
        MockUniswapV3Pool poolV3Mid = new MockUniswapV3Pool(address(token0), address(token1), 3000);
        MockNonfungiblePositionManager positionManagerV3Mid = new MockNonfungiblePositionManager();
        UniswapV3Adapter adapterV3Mid = new UniswapV3Adapter(
            address(vault),
            address(token0),
            address(token1),
            address(positionManagerV3Mid),
            address(poolV3Mid),
            tickLower,
            tickUpper
        );
        poolV3Mid.setSlot0FromTick(0);
        poolV3Mid.setTwapTick(0);

        V3Valuator valuatorV3Mid = new V3Valuator(address(adapterV3Mid), twapWindow);
        vault.setVenue(V3_MID_VENUE_ID, address(adapterV3Mid), V3_MID_LABEL, true);
        vault.setVenueValuator(V3_MID_VENUE_ID, address(valuatorV3Mid));

        // Alice owns a partial vault share after Bob makes an equal deposit.
        uint256 aliceShares = _mintAndDeposit(token0, token1, vault, alice, userAmount0, userAmount1);
        _mintAndDeposit(token0, token1, vault, bob, userAmount0, userAmount1);

        uint256 lowLiquidity = _deployVaultToV3(vault, token0, token1, poolV3Low, positionManagerV3Low,
                            V3_LOW_VENUE_ID, tickLower, tickUpper, v3LowAmount0, v3LowAmount1);
        uint256 midLiquidity = _deployVaultToV3(vault, token0, token1, poolV3Mid, positionManagerV3Mid,
                            V3_MID_VENUE_ID, tickLower, tickUpper, v3MidAmount0, v3MidAmount1);

        assertEq(token0.balanceOf(address(vault)), 0);
        assertEq(token1.balanceOf(address(vault)), 0);

        uint256 deadline = block.timestamp + 1 hours;

        uint256 requestId = _queueRedeem(alice, alice, aliceShares, deadline);

        uint256 supply = vault.totalSupply();
        uint256 lowLiquidityToWithdraw = lowLiquidity * aliceShares / supply;
        uint256 midLiquidityToWithdraw = midLiquidity * aliceShares / supply;

        // Both V3 positions must supply a nonzero proportional amount.
        assertGt(lowLiquidityToWithdraw, 0);
        assertGt(midLiquidityToWithdraw, 0);

        uint256 expectedLowAmount0 = v3LowAmount0 * lowLiquidityToWithdraw / lowLiquidity;
        uint256 expectedLowAmount1 = v3LowAmount1 * lowLiquidityToWithdraw / lowLiquidity;

        uint256 expectedMidAmount0 = v3MidAmount0 * midLiquidityToWithdraw / midLiquidity;
        uint256 expectedMidAmount1 = v3MidAmount1 * midLiquidityToWithdraw / midLiquidity;

        (uint256 lowPoolAmount0, uint256 lowPoolAmount1) = _mapPoolAmounts(token0, token1, expectedLowAmount0, expectedLowAmount1);
        positionManagerV3Low.setNextDecreaseResult(lowPoolAmount0, lowPoolAmount1);

        (uint256 midPoolAmount0, uint256 midPoolAmount1) = _mapPoolAmounts(token0, token1, expectedMidAmount0, expectedMidAmount1);
        positionManagerV3Mid.setNextDecreaseResult(midPoolAmount0, midPoolAmount1);

        bytes memory v3Params = _v3Params(0, 0, deadline, tickLower, tickUpper);
        VenueWithdrawalParams[] memory params = new VenueWithdrawalParams[](2);
        params[0] = VenueWithdrawalParams(V3_LOW_VENUE_ID, v3Params);
        params[1] = VenueWithdrawalParams(V3_MID_VENUE_ID, v3Params);

        vault.setKeeper(bob);
        vm.prank(bob);
        (uint256 amount0Out, uint256 amount1Out) = redemptionManager.processNextRedeemRequest(params);

        // Alice receives the proceeds even though Bob submitted the transaction.
        assertEq(amount0Out, expectedLowAmount0 + expectedMidAmount0);
        assertEq(amount1Out, expectedLowAmount1 + expectedMidAmount1);

        assertEq(token0.balanceOf(alice), amount0Out);
        assertEq(token1.balanceOf(alice), amount1Out);
        assertEq(vault.balanceOf(alice), 0);

        assertEq(vault.venueLiquidity(V3_LOW_VENUE_ID), lowLiquidity - lowLiquidityToWithdraw);
        assertEq(vault.venueLiquidity(V3_MID_VENUE_ID), midLiquidity - midLiquidityToWithdraw);
        assertTrue(adapterV3Low.hasPosition());
        assertTrue(adapterV3Mid.hasPosition());

        assertEq(uint256(_getRedeemRequestStatus(requestId)), uint256(RedemptionManager.RedeemRequestStatus.PROCESSED));
    }

    /// @notice Verifies a batch emergency exit skips a failing venue and withdraws a healthy venue.
    function test_EmergencyExit_SkipsFailingVenue() public {
        _seedV2AndV3();

        assertFalse(vault.paused());

        // Simulate a broken V2 venue and verify its isolated exit fails.
        routerV2.setRevertOnRemoveLiquidity(true);
        // Configure the healthy V3 venue to return its underlying tokens.
        (uint256 poolAmount0, uint256 poolAmount1) = _mapPoolAmounts(token0, token1, V3_AMOUNT0, V3_AMOUNT1);
        positionManagerV3Low.setNextDecreaseResult(poolAmount0, poolAmount1);
        vault.emergencyExit(_emptyWithdrawalParams());

        // The failing V2 position remains deployed.
        assertEq(vault.venueLiquidity(V2_VENUE_ID), V2_LIQUIDITY);
        assertTrue(adapterV2.hasPosition());

        // The healthy V3 position returns to idle.
        assertEq(vault.venueLiquidity(V3_LOW_VENUE_ID), 0);
        assertFalse(adapterV3Low.hasPosition());

        assertEq(token0.balanceOf(address(vault)), V3_AMOUNT0);
        assertEq(token1.balanceOf(address(vault)), V3_AMOUNT1);
        assertTrue(vault.paused());
    }

    function test_TotalAssets_SumsIdleAndAllVenues() public {
        _seedV2AndV3();

        pairV2.setReserves(uint112(V2_AMOUNT0), uint112(V2_AMOUNT1));

        token0.mint(address(vault), 1 ether);
        token1.mint(address(vault), 2e6);

        (uint256 price0, uint256 price1) = oracle.getPrices();
        uint256 idleValue = VaultMath.getAssetsTotalValue(
            token0.balanceOf(address(vault)),
            price0,
            decimals0,
            token1.balanceOf(address(vault)),
            price1,
            decimals1
        );
        uint256 expected = idleValue + valuatorV2.getValueInBase(price0, price1) + valuatorV3.getValueInBase(price0, price1);

        assertEq(vault.totalAssets(), expected);
    }

    /// @notice Verifies that idle redemption leaves V2 and V3 positions unchanged.
    function test_Redeem_UsesIdleBufferWithoutChangingMultiVenuePositions() public {
        (, uint256 v3Liquidity) = _seedV2AndV3();

        pairV2.setReserves(uint112(V2_AMOUNT0), uint112(V2_AMOUNT1));

        // Provide idle assets without changing the share supply.
        token0.mint(address(vault), 1 ether);
        token1.mint(address(vault), 2e6);

        uint256 shares = 1 ether;
        uint256 aliceSharesBefore = vault.balanceOf(alice);
        uint256 v3TokenId = adapterV3Low.tokenId();

        // Both tokens are priced at 1, giving an idle value of 3e18.
        uint256 redeemValue = vault.totalAssets() * shares / vault.totalSupply();

        uint256 expected0 = 1 ether * redeemValue / 3 ether;
        uint256 expected1 = 2e6 * redeemValue / 3 ether;

        vm.prank(alice);
        (uint256 amount0Out, uint256 amount1Out) = vault.redeem(shares, alice, alice, 0, 0);

        assertEq(amount0Out, expected0);
        assertEq(amount1Out, expected1);
        assertEq(vault.balanceOf(alice), aliceSharesBefore - shares);

        // V2 liquidity remains unchanged.
        assertEq(vault.venueLiquidity(V2_VENUE_ID), V2_LIQUIDITY);
        assertEq(pairV2.balanceOf(address(adapterV2)), V2_LIQUIDITY);

        // The original V3 position retains its liquidity.
        assertEq(vault.venueLiquidity(V3_LOW_VENUE_ID), v3Liquidity);
        assertEq(adapterV3Low.tokenId(), v3TokenId);

        (,,,,,,, uint128 positionLiquidity,,,,) = positionManagerV3Low.positions(v3TokenId);

        assertEq(uint256(positionLiquidity), v3Liquidity);
    }
}
