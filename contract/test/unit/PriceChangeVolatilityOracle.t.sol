// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Test.sol";
import {PriceChangeVolatilityOracle} from "../../src/oracles/VolatilityOracle.sol";
import "../mocks/MockOracles.sol";

/// @notice Tests price-change based volatility calculation.
contract PriceChangeVolatilityOracleTest is Test {
    MockPriceOracle public priceOracle;
    PriceChangeVolatilityOracle public volatilityOracle;
    uint32 public minUpdateInterval = 300;

    function setUp() public {
        priceOracle = new MockPriceOracle();
        volatilityOracle = new PriceChangeVolatilityOracle(address(priceOracle), minUpdateInterval);
    }

    /// @notice Constructor rejects a zero price oracle address.
    function test_Constructor_RevertsWhenPriceOracleIsZero() public {
        vm.expectRevert(PriceChangeVolatilityOracle.ZeroAddress.selector);
        new PriceChangeVolatilityOracle(address(0), minUpdateInterval);
    }

    /// @notice First update initializes snapshots without volatility.
    function test_Update_InitializesSnapshotOnFirstUpdate() public {
        priceOracle.setPrices(100e18, 200e18);
        volatilityOracle.update();

        assertEq(volatilityOracle.lastPrice0(), 100e18);
        assertEq(volatilityOracle.lastPrice1(), 200e18);
        assertEq(volatilityOracle.volatilityBps(), 0);
    }

    /// @notice Rejects a second update before the configured sampling interval elapses.
    function test_Update_RevertsWhenCalledBeforeMinInterval() public {
        // The first update creates the initial price snapshot.
        priceOracle.setPrices(100e18, 200e18);
        volatilityOracle.update();

        uint256 lastPrice0Before = volatilityOracle.lastPrice0();
        uint256 lastPrice1Before = volatilityOracle.lastPrice1();
        uint256 lastTimestampBefore = volatilityOracle.lastUpdateTimestamp();

        // Simulate a caller trying to refresh the baseline one second too early.
        vm.warp(block.timestamp + minUpdateInterval - 1);
        priceOracle.setPrices(110e18, 220e18);

        vm.expectRevert(PriceChangeVolatilityOracle.IntervalTooShort.selector);
        volatilityOracle.update();

        // A rejected update must not replace the prior volatility baseline.
        assertEq(volatilityOracle.lastPrice0(), lastPrice0Before);
        assertEq(volatilityOracle.lastPrice1(), lastPrice1Before);
        assertEq(volatilityOracle.lastUpdateTimestamp(), lastTimestampBefore);
    }

    /// @notice Price increases produce the larger two-token change.
    function test_Update_ComputesVolatilityWhenPricesIncrease() public {
        priceOracle.setPrices(100e18, 200e18);
        volatilityOracle.update();

        vm.warp(block.timestamp + minUpdateInterval);

        priceOracle.setPrices(110e18, 210e18);
        volatilityOracle.update();

        assertEq(volatilityOracle.lastPrice0(), 110e18);
        assertEq(volatilityOracle.lastPrice1(), 210e18);
        assertEq(volatilityOracle.volatilityBps(), 1000);
    }

    /// @notice Price decreases use absolute price changes.
    function test_Update_ComputesVolatilityWhenPricesDecrease() public {
        priceOracle.setPrices(100e18, 200e18);
        volatilityOracle.update();

        vm.warp(block.timestamp + minUpdateInterval);

        priceOracle.setPrices(90e18, 190e18);
        volatilityOracle.update();

        assertEq(volatilityOracle.lastPrice0(), 90e18);
        assertEq(volatilityOracle.lastPrice1(), 190e18);
        assertEq(volatilityOracle.volatilityBps(), 1000);
    }

    /// @notice Opposite-direction moves still use absolute changes.
    function test_Update_ComputesVolatilityWhenPricesMoveInOppositeDirections() public {
        priceOracle.setPrices(100e18, 200e18);
        volatilityOracle.update();

        vm.warp(block.timestamp + minUpdateInterval);

        priceOracle.setPrices(105e18, 170e18);
        volatilityOracle.update();

        assertEq(volatilityOracle.lastPrice0(), 105e18);
        assertEq(volatilityOracle.lastPrice1(), 170e18);
        assertEq(volatilityOracle.volatilityBps(), 1500);
    }

    /// @notice update reverts when token0 price is zero.
    function test_Update_RevertsWhenPrice0IsZero() public {
        priceOracle.setPrices(0, 1e18);
        vm.expectRevert(PriceChangeVolatilityOracle.InvalidPrice.selector);
        volatilityOracle.update();
    }

    /// @notice update reverts when token1 price is zero.
    function test_Update_RevertsWhenPrice1IsZero() public {
        priceOracle.setPrices(1e18, 0);
        vm.expectRevert(PriceChangeVolatilityOracle.InvalidPrice.selector);
        volatilityOracle.update();
    }
}
