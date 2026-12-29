// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {RebalanceTypes} from "../libraries/RebalanceTypes.sol";

/// @notice Adapter-specific parameters for withdrawing liquidity from a venue.
struct VenueWithdrawalParams {
    uint256 venueId;
    bytes params;
}

// ============================================
// Oracle Interfaces
// ============================================

/// @title IPriceOracle
/// @notice Minimal read-only interface that supplies token0-denominated prices to the vault.
/// @dev Both prices use the same numeraire. The vault treats token0 as the base asset, so price0 is 1e18.
interface IPriceOracle {
    /// @notice Returns the current prices of token0 and token1 in token0.
    /// @return price0 Price of one whole token0 in token0, scaled by 1e18.
    /// @return price1 Price of one whole token1 in token0, scaled by 1e18.
    function getPrices() external view returns (uint256 price0, uint256 price1);

    /// @notice Returns the timestamp of the latest successful price update.
    /// @return timestamp Unix timestamp when the current prices were produced.
    function lastUpdatedAt() external view returns (uint256 timestamp);
}


/// @notice Provides a volatility value in basis points.
interface IVolatilityOracle {
    /// @notice Returns the current volatility estimate in basis points.
    function getVolatilityBps() external view returns (uint256 volatilityBps);
}


// ============================================
// Strategy Interfaces
// ============================================

/// @notice Strategy interface for building vault rebalance target plans.
interface IRebalanceStrategy {
    /// @notice Builds a target plan for the calling vault to execute.
    /// @param vault Vault requesting the target plan.
    /// @param data Opaque strategy-specific input.
    /// @return targets Target venue allocations to execute.
    function buildTargets(address vault, bytes calldata data) external view returns (
        RebalanceTypes.RebalanceTarget[] memory targets
    );
}

/// @notice Calculates minimum acceptable token amounts for V3 liquidity execution.
interface ISlippageController {
    /// @notice Per-target slippage and TWAP validation inputs.
    struct SlippageParams {
        /// @notice Maximum allowed slippage and spot-to-TWAP deviation in basis points.
        uint256 maxSlippageBps;
        /// @notice Historical window used to read the V3 TWAP.
        uint32 twapWindow;
    }

    /// @notice Returns the V3 adapter bound to a venue id for pool validation.
    function venueAdapters(uint256 venueId) external view returns (address);

    /// @notice Returns minimum acceptable amounts for a target venue and desired token amounts.
    /// @param targetVenueId Venue id receiving liquidity.
    /// @param amount0 Desired vault token0 amount.
    /// @param amount1 Desired vault token1 amount.
    /// @param params Slippage and TWAP validation inputs.
    function calculateMinAmounts(
        uint256 targetVenueId,
        uint256 amount0,
        uint256 amount1,
        SlippageParams calldata params
    ) external view returns (uint256 minAmount0, uint256 minAmount1);
}


// ============================================
// Redemption Interfaces
// ============================================

/// @notice Minimal redemption-manager interface consumed by the vault.
interface IRedemptionManager {
    /// @notice Returns whether a queued redemption is currently active.
    function isProcessing() external view returns (bool);
}


/// @notice Minimal vault interface consumed by the redemption manager.
interface IRedemptionVault {
    /// @notice Returns the vault owner used for redemption administration.
    function owner() external view returns (address);

    /// @notice Returns the keeper authorized to process queued redemptions.
    function keeper() external view returns (address);

    /// @notice Returns the first underlying token.
    function token0() external view returns (address);

    /// @notice Returns the second underlying token.
    function token1() external view returns (address);

    /// @notice Returns the number of registered venues.
    function venueCount() external view returns (uint256);

    /// @notice Returns the venue id stored at `index`.
    function venueIds(uint256 index) external view returns (uint256);

    /// @notice Returns the vault's tracked liquidity for `venueId`.
    function venueLiquidity(uint256 venueId) external view returns (uint256);

    /// @notice Accrues elapsed management fees before share-based redemption accounting.
    /// @return feeShares Vault shares minted to the configured fee recipient.
    function accrueManagementFee() external returns (uint256 feeShares);

    /// @notice Returns whether the requested shares require asynchronous settlement.
    function requiresQueuedRedeem(uint256 shares) external view returns (bool);

    /// @notice Returns whether the vault is paused.
    function paused() external view returns (bool);

    /// @notice Withdraws request-specific liquidity from one venue into the vault.
    function fundQueuedRedeemFromVenue(
        uint256 venueId,
        uint256 liquidity,
        uint256 requestShares,
        uint256 totalSharesSnapshot,
        bytes calldata params
    ) external returns (uint256 requestAmount0, uint256 requestAmount1);

    /// @notice Burns escrowed shares and pays the redemption proceeds to the receiver.
    function settleQueuedRedeem(
        uint256 shares,
        uint256 totalSharesSnapshot,
        address receiver,
        address shareOwner,
        uint256 amount0Out,
        uint256 amount1Out
    ) external;
}
