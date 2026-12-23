// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IPriceOracle, IVolatilityOracle} from "../interfaces/ICoreInterfaces.sol";

import {V3TWAPOracle} from "./TWAPOracle.sol";
import {V3TwapLib} from "../libraries/UniswapV3Math.sol";

// ============================================
// Price Change Volatility Oracle
// ============================================

/// @notice Converts two-token price changes into a volatility value.
contract PriceChangeVolatilityOracle is IVolatilityOracle {
    // ============================================
    // Constants
    // ============================================
    /// @notice Basis point denominator, where 10_000 equals 100%.
    uint256 internal constant BPS = 10_000;

    // ============================================
    // State Variables
    // ============================================
    /// @notice Price source used for volatility calculation.
    IPriceOracle public immutable priceOracle;

    /// @notice Minimum seconds required between successful price samples.
    uint32 public immutable minUpdateInterval;

    /// @notice Timestamp of the last successful price sample.
    uint256 public lastUpdateTimestamp;

    /// @notice Last sampled token0 price.
    uint256 public lastPrice0;

    /// @notice Last sampled token1 price.
    uint256 public lastPrice1;

    /// @notice Latest volatility value in basis points.
    uint256 public volatilityBps;

    // ============================================
    // Events
    // ============================================
    /// @notice Emitted after volatility is updated from a new price sample.
    event VolatilityUpdated(uint256 price0, uint256 price1, uint256 volatilityBps);

    // ============================================
    // Custom Errors
    // ============================================
    error ZeroAddress();
    error InvalidPrice();
    error InvalidInterval();
    error IntervalTooShort();

    // ============================================
    // Constructor
    // ============================================
    /// @notice Initializes the oracle with a price source and minimum update interval.
    /// @param _priceOracle Price source used for volatility calculation.
    /// @param _minUpdateInterval Minimum seconds required between successful updates.
    constructor(address _priceOracle, uint32 _minUpdateInterval) {
        if (_priceOracle == address(0)) revert ZeroAddress();
        if (_minUpdateInterval == 0) revert InvalidInterval();

        priceOracle = IPriceOracle(_priceOracle);
        minUpdateInterval = _minUpdateInterval;
    }

    // ============================================
    // Functions
    // ============================================
    /// @notice Samples current prices and updates volatility.
    function update() external {
        if (lastUpdateTimestamp != 0 && block.timestamp < lastUpdateTimestamp + minUpdateInterval) {
            revert IntervalTooShort();
        }

        (uint256 price0, uint256 price1) = priceOracle.getPrices();
        if (price0 == 0 || price1 == 0) revert InvalidPrice();

        if (lastPrice0 == 0 || lastPrice1 == 0) {
            lastPrice0 = price0;
            lastPrice1 = price1;
            lastUpdateTimestamp = block.timestamp;
            return;
        }

        uint256 diff0 = _absDiff(price0, lastPrice0);
        uint256 diff1 = _absDiff(price1, lastPrice1);

        uint256 priceChangeBps0 = diff0 * BPS / lastPrice0;
        uint256 priceChangeBps1 = diff1 * BPS / lastPrice1;

        volatilityBps = priceChangeBps0 > priceChangeBps1 ? priceChangeBps0 : priceChangeBps1;
        lastPrice0 = price0;
        lastPrice1 = price1;
        lastUpdateTimestamp = block.timestamp;

        emit VolatilityUpdated(price0, price1, volatilityBps);
    }

    // ============================================
    // View Functions
    // ============================================
    /// @inheritdoc IVolatilityOracle
    function getVolatilityBps() external view returns (uint256) {
        return volatilityBps;
    }

    // ============================================
    // Internal Functions
    // ============================================
    /// @notice Returns the absolute difference between two values.
    function _absDiff(uint256 a, uint256 b) internal pure returns (uint256) {
        return a >= b ? (a - b) : (b - a);
    }
}


// ============================================
// V3 TWAP Volatility Oracle
// ============================================

/// @notice Measures market volatility as spot price deviation from a V3 TWAP.
contract V3TwapVolatilityOracle is V3TWAPOracle, IVolatilityOracle {
    uint32 public immutable twapWindow;

    error InvalidTwapWindow();

    constructor(address _pool, uint32 _twapWindow) V3TWAPOracle(_pool) {
        if (_twapWindow == 0) revert InvalidTwapWindow();
        twapWindow = _twapWindow;
    }

    /// @notice Returns the current spot price from pool slot0.
    function getSpotPrice() public view returns (uint256 price) {
        price = V3TwapLib.getSpotPrice(pool);
    }

    /// @inheritdoc IVolatilityOracle
    function getVolatilityBps() public view override returns (uint256 volatilityBps) {
        uint256 spotPrice = getSpotPrice();
        uint256 twapPrice = getTWAP(twapWindow);
        volatilityBps = V3TwapLib.getDeviationBps(spotPrice, twapPrice);
    }
}
