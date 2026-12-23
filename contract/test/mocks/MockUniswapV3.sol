// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IUniswapV3Pool, INonfungiblePositionManager} from "../../src/interfaces/IUniswapV3.sol";
import {AdaptiveLPVault} from "../../src/vault/AdaptiveLPVault.sol";
import "../../src/libraries/UniswapV3Math.sol";
import {MockERC20} from "./MockTokens.sol";

// ============================================
// Uniswap V3 Pool
// ============================================

/// @title MockUniswapV3Pool
/// @notice Minimal Uniswap V3 pool mock used by adapter tests.
/// @dev Keeps token order canonical and exposes only the pool fields currently used by the adapter.
contract MockUniswapV3Pool is IUniswapV3Pool {
    address public token0;
    address public token1;
    uint24 public fee;
    int24 public currentTick;
    int24 public twapTick;
    uint160 public sqrtPriceX96;
    int24 public tickSpacing;

    error InvalidFee();
    error ObservationTooOld();

    /// @notice Creates a mock pool for the given token pair and fee tier.
    /// @dev The token addresses are sorted to match Uniswap V3 pool token ordering.
    constructor(address _token0, address _token1, uint24 _fee) {
        (token0, token1) = _token0 < _token1 ? (_token0, _token1) : (_token1, _token0);
        fee = _fee;
        tickSpacing = _tickSpacingForFee(_fee);
        currentTick = 0;
        twapTick = currentTick;
        sqrtPriceX96 = TickMath.getSqrtRatioAtTick(currentTick); // 2^96
    }

    /// @notice Sets slot0 using a tick-derived sqrt price.
    /// @dev Use this in most tests to keep tick and sqrtPriceX96 consistent.
    function setSlot0FromTick(int24 _tick) external {
        currentTick = _tick;
        sqrtPriceX96 = TickMath.getSqrtRatioAtTick(_tick);
    }

    /// @notice Sets slot0 directly.
    /// @dev Use this for tests that intentionally need a custom price/tick combination.
    function setSlot0(uint160 _sqrtPriceX96, int24 _tick) external {
        sqrtPriceX96 = _sqrtPriceX96;
        currentTick = _tick;
    }

    /// @notice Sets the average tick returned by observe for TWAP tests.
    function setTwapTick(int24 _twapTick) external {
        twapTick = _twapTick;
    }

    /// @inheritdoc IUniswapV3Pool
    function slot0() external view returns (
        uint160, int24, uint16, uint16, uint16, uint8, bool
    ) {
        return (sqrtPriceX96, currentTick, 0, 0, 0, 0, true);
    }

    /// @inheritdoc IUniswapV3Pool
    function observe(uint32[] calldata secondsAgos) external view returns (
        int56[] memory tickCumulatives,
        uint160[] memory secondsPerLiquidityCumulativeX128s
    ) {
        tickCumulatives = new int56[](secondsAgos.length);
        secondsPerLiquidityCumulativeX128s = new uint160[](secondsAgos.length);

        for (uint256 i = 0; i < secondsAgos.length; i++) {
            if (secondsAgos[i] > block.timestamp) revert ObservationTooOld();

            uint56 observationTime = uint56(block.timestamp - secondsAgos[i]);
            tickCumulatives[i] = int56(twapTick) * int56(observationTime);
        }
    }

    function _tickSpacingForFee(uint24 _fee) internal pure returns (int24) {
        if (_fee == 500) return 10;     // 0.05% fee = 500   -> tickSpacing = 10
        if (_fee == 3000) return 60;    // 0.30% fee = 3000  -> tickSpacing = 60
        if (_fee == 10000) return 200;  // 1.00% fee = 10000 -> tickSpacing = 200
        revert InvalidFee();
    }
}


// ============================================
// Nonfungible Position Manager
// ============================================

/// @title MockNonfungiblePositionManager
/// @notice Minimal Uniswap V3 position manager mock for adapter tests.
/// @dev Stores a single position state per tokenId and uses preprogrammed return values for deterministic tests.
contract MockNonfungiblePositionManager is INonfungiblePositionManager {
    struct Position {
        uint96 nonce;
        address operator;
        address token0;
        address token1;
        uint24 fee;
        int24 tickLower;
        int24 tickUpper;
        uint128 liquidity;
        uint256 feeGrowthInside0LastX128;
        uint256 feeGrowthInside1LastX128;
        uint128 tokensOwed0;
        uint128 tokensOwed1;
        bool exists;
    }

    uint256 public nextTokenId = 1;

    AdaptiveLPVault private reentryVault;

    mapping(uint256 => Position) internal _positions;

    // Pre-programmed results for deterministic tests.
    uint128 public nextMintLiquidity;
    uint256 public nextMintAmount0Used;
    uint256 public nextMintAmount1Used;

    uint128 public nextIncreaseLiquidity;
    uint256 public nextIncreaseAmount0Used;
    uint256 public nextIncreaseAmount1Used;

    uint256 public nextDecreaseAmount0;
    uint256 public nextDecreaseAmount1;

    uint256 public lastMintAmount0Min;
    uint256 public lastMintAmount1Min;
    uint256 public lastMintDeadline;

    uint256 public lastIncreaseAmount0Min;
    uint256 public lastIncreaseAmount1Min;
    uint256 public lastIncreaseDeadline;

    uint256 public lastDecreaseAmount0Min;
    uint256 public lastDecreaseAmount1Min;
    uint256 public lastDecreaseDeadline;

    int24 public lastMintTickLower;
    int24 public lastMintTickUpper;

    /// @notice Configures the vault callback attempted during mint.
    function setReentryVault(AdaptiveLPVault _vault) external {
        reentryVault = _vault;
    }

    /// @notice Sets the next mint result returned by the mock.
    function setNextMintResult(
        uint128 liquidity_,
        uint256 amount0Used_,
        uint256 amount1Used_
    ) external {
        nextMintLiquidity = liquidity_;
        nextMintAmount0Used = amount0Used_;
        nextMintAmount1Used = amount1Used_;
    }

    /// @notice Sets the next increase-liquidity result returned by the mock.
    function setNextIncreaseResult(
        uint128 liquidity_,
        uint256 amount0Used_,
        uint256 amount1Used_
    ) external {
        nextIncreaseLiquidity = liquidity_;
        nextIncreaseAmount0Used = amount0Used_;
        nextIncreaseAmount1Used = amount1Used_;
    }

    /// @notice Sets the next decrease-liquidity result returned by the mock.
    function setNextDecreaseResult(
        uint256 amount0_,
        uint256 amount1_
    ) external {
        nextDecreaseAmount0 = amount0_;
        nextDecreaseAmount1 = amount1_;
    }

    /// @notice Overrides the owed amounts for a stored position.
    function setTokensOwed(
        uint256 tokenId,
        uint128 owed0,
        uint128 owed1
    ) external {
        Position storage p = _positions[tokenId];
        require(p.exists, "NO_POSITION");
        p.tokensOwed0 = owed0;
        p.tokensOwed1 = owed1;
    }

    /// @inheritdoc INonfungiblePositionManager
    function positions(uint256 tokenId) external view returns (
        uint96 nonce,
        address operator,
        address token0,
        address token1,
        uint24 fee,
        int24 tickLower,
        int24 tickUpper,
        uint128 liquidity,
        uint256 feeGrowthInside0LastX128,
        uint256 feeGrowthInside1LastX128,
        uint128 tokensOwed0,
        uint128 tokensOwed1
    ) {
        Position memory p = _positions[tokenId];
        return (
            p.nonce,
            p.operator,
            p.token0,
            p.token1,
            p.fee,
            p.tickLower,
            p.tickUpper,
            p.liquidity,
            p.feeGrowthInside0LastX128,
            p.feeGrowthInside1LastX128,
            p.tokensOwed0,
            p.tokensOwed1
        );
    }

    /// @inheritdoc INonfungiblePositionManager
    function mint(INonfungiblePositionManager.MintParams calldata params)
        external payable returns (uint256 tokenId, uint128 liquidity, uint256 amount0, uint256 amount1)
    {
        _attemptVaultReentry();

        tokenId = nextTokenId++;
        lastMintAmount0Min = params.amount0Min;
        lastMintAmount1Min = params.amount1Min;
        lastMintDeadline = params.deadline;
        lastMintTickLower = params.tickLower;
        lastMintTickUpper = params.tickUpper;

        liquidity = nextMintLiquidity;
        amount0 = nextMintAmount0Used;
        amount1 = nextMintAmount1Used;

        MockERC20(params.token0).transferFrom(msg.sender, address(this), amount0);
        MockERC20(params.token1).transferFrom(msg.sender, address(this), amount1);

        _positions[tokenId] = Position({
            nonce: 0,
            operator: address(0),
            token0: params.token0,
            token1: params.token1,
            fee: params.fee,
            tickLower: params.tickLower,
            tickUpper: params.tickUpper,
            liquidity: liquidity,
            feeGrowthInside0LastX128: 0,
            feeGrowthInside1LastX128: 0,
            tokensOwed0: 0,
            tokensOwed1: 0,
            exists: true
        });

        _resetMintState();
    }

    /// @inheritdoc INonfungiblePositionManager
    function increaseLiquidity(INonfungiblePositionManager.IncreaseLiquidityParams calldata params)
        external payable returns (uint128 liquidity, uint256 amount0, uint256 amount1)
    {
        Position storage p = _positions[params.tokenId];
        require(p.exists, "NO_POSITION");

        lastIncreaseAmount0Min = params.amount0Min;
        lastIncreaseAmount1Min = params.amount1Min;
        lastIncreaseDeadline = params.deadline;

        liquidity = nextIncreaseLiquidity;
        amount0 = nextIncreaseAmount0Used;
        amount1 = nextIncreaseAmount1Used;

        MockERC20(p.token0).transferFrom(msg.sender, address(this), amount0);
        MockERC20(p.token1).transferFrom(msg.sender, address(this), amount1);

        p.liquidity += liquidity;

        _resetIncreaseState();
    }

    /// @inheritdoc INonfungiblePositionManager
    function decreaseLiquidity(INonfungiblePositionManager.DecreaseLiquidityParams calldata params)
        external payable returns (uint256 amount0, uint256 amount1)
    {
        Position storage p = _positions[params.tokenId];

        require(p.exists, "NO_POSITION");
        require(p.liquidity >= params.liquidity, "Insufficient liquidity");
        lastDecreaseAmount0Min = params.amount0Min;
        lastDecreaseAmount1Min = params.amount1Min;
        lastDecreaseDeadline = params.deadline;

        p.liquidity -= params.liquidity;

        amount0 = nextDecreaseAmount0;
        amount1 = nextDecreaseAmount1;
        p.tokensOwed0 += uint128(amount0);
        p.tokensOwed1 += uint128(amount1);

        _resetDecreaseState();
    }

    /// @inheritdoc INonfungiblePositionManager
    function collect(INonfungiblePositionManager.CollectParams calldata params)
        external payable returns (uint256 amount0, uint256 amount1)
    {
        Position storage p = _positions[params.tokenId];

        require(p.exists, "NO_POSITION");
        amount0 = p.tokensOwed0 > params.amount0Max ? params.amount0Max : p.tokensOwed0;
        amount1 = p.tokensOwed1 > params.amount1Max ? params.amount1Max : p.tokensOwed1;

        p.tokensOwed0 -= uint128(amount0);
        p.tokensOwed1 -= uint128(amount1);

        if (amount0 > 0) MockERC20(p.token0).transfer(params.recipient, amount0);
        if (amount1 > 0) MockERC20(p.token1).transfer(params.recipient, amount1);
    }

    /// @inheritdoc INonfungiblePositionManager
    function burn(uint256 tokenId) external payable {
        require(_positions[tokenId].exists, "NO_POSITION");
        require(_positions[tokenId].liquidity == 0, "Position not empty");
        require(_positions[tokenId].tokensOwed0 == 0 && _positions[tokenId].tokensOwed1 == 0, "Fees not collected");
        delete _positions[tokenId];
    }

    /// @notice Adds owed amounts to an existing test position.
    function addFees(uint256 tokenId, uint128 amount0, uint128 amount1) external {
        Position storage p = _positions[tokenId];
        require(p.exists, "NO_POSITION");

        p.tokensOwed0 += amount0;
        p.tokensOwed1 += amount1;

        if (amount0 > 0) MockERC20(p.token0).mint(address(this), amount0);
        if (amount1 > 0) MockERC20(p.token1).mint(address(this), amount1);
    }

    /// @notice Clears the preprogrammed mint result.
    function _resetMintState() internal {
        nextMintLiquidity = 0;
        nextMintAmount0Used = 0;
        nextMintAmount1Used = 0;
    }

    /// @notice Clears the preprogrammed increase result.
    function _resetIncreaseState() internal {
        nextIncreaseLiquidity = 0;
        nextIncreaseAmount0Used = 0;
        nextIncreaseAmount1Used = 0;
    }


    /// @notice Clears the preprogrammed decrease result.
    function _resetDecreaseState() internal {
        nextDecreaseAmount0 = 0;
        nextDecreaseAmount1 = 0;
    }

    /// @dev Invokes the configured callback to simulate a malicious position-manager reentry.
    function _attemptVaultReentry() internal {
        if (address(reentryVault) == address(0)) return;

        reentryVault.accrueManagementFee();
    }
}
