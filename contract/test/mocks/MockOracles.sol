// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IPriceOracle, IVolatilityOracle} from "../../src/interfaces/ICoreInterfaces.sol";

/// @title MockPriceOracle
/// @notice Test-only price oracle with manually configurable token prices.
contract MockPriceOracle is IPriceOracle {
    uint256 public price0;
    uint256 public price1;

    /// @notice Timestamp when the mock prices were last updated.
    uint256 public override lastUpdatedAt;

    /// @notice Sets the mock prices returned by {getPrices}.
    /// @param _price0 Price of one whole token0.
    /// @param _price1 Price of one whole token1.
    function setPrices(uint256 _price0, uint256 _price1) external {
        price0 = _price0;
        price1 = _price1;
        lastUpdatedAt = block.timestamp;
    }

    /// @inheritdoc IPriceOracle
    function getPrices() external view returns (uint256, uint256) {
        return (price0, price1);
    }
}

/// @notice Test-only reference oracle that mirrors another price oracle.
contract MockForwardingPriceOracle is IPriceOracle {
    IPriceOracle public immutable source;

    error ZeroAddress();

    constructor(address _source) {
        if (_source == address(0)) revert ZeroAddress();
        source = IPriceOracle(_source);
    }

    function getPrices() external view returns (uint256 price0, uint256 price1){
          return source.getPrices();
    }

    function lastUpdatedAt() external view returns (uint256) {
        return source.lastUpdatedAt();
    }
}

/// @notice Test volatility oracle with manually controlled output.
contract MockVolatilityOracle is IVolatilityOracle {
    uint256 public volatilityBps;

    /// @notice Sets the volatility returned by the mock.
    function setVolatilityBps(uint256 value) external {
        volatilityBps = value;
    }

    /// @notice Returns the configured volatility value.
    function getVolatilityBps() external view returns (uint256) {
        return volatilityBps;
    }
}
