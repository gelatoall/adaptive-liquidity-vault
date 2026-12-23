// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

// ============================================
// Standard ERC20
// ============================================

/// @title MockERC20
/// @dev Minimal ERC20 mock with configurable decimals and unrestricted minting for tests.
contract MockERC20 is ERC20 {
    uint8 private immutable _customDecimals;

    /// @param name Token name used by the ERC20 metadata extension.
    /// @param symbol Token symbol used by the ERC20 metadata extension.
    /// @param _decimals Token decimals returned by {decimals}.
    constructor(
        string memory name,
        string memory symbol,
        uint8 _decimals
    ) ERC20(name, symbol) {
        _customDecimals = _decimals;
    }

    /// @notice Returns the configured token decimals for this mock.
    function decimals() public view override returns (uint8) {
        return _customDecimals;
    }

    /// @notice Mints tokens to the target account.
    /// @param to Recipient of the minted tokens.
    /// @param amount Raw token amount to mint.
    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    /// @notice Burns tokens from the target account.
    /// @param from Account whose balance is reduced.
    /// @param amount Raw token amount to burn.
    function burn(address from, uint256 amount) external {
        _burn(from, amount);
    }
}

// ============================================
// Fee-on-Transfer ERC20
// ============================================

/// @dev Test ERC20 that deducts a configurable fee from ordinary transfers.
contract MockFeeOnTransferERC20 is ERC20 {
    uint256 public immutable feeBps;
    address public immutable feeRecipient;
    uint8 private immutable _customDecimals;

    constructor(
        string memory name,
        string memory symbol,
        uint8 decimals_,
        uint256 feeBps_,
        address feeRecipient_
    ) ERC20(name, symbol) {
        _customDecimals = decimals_;
        feeBps = feeBps_;
        feeRecipient = feeRecipient_;
    }

    function decimals() public view override returns (uint8) {
        return _customDecimals;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function _update(address from, address to, uint256 amount) internal override {
        // Mint and burn remain fee-free; ordinary transfers pay the configured fee.
        if (from == address(0) || to == address(0) || feeBps == 0) {
            super._update(from, to, amount);
            return;
        }

        uint256 fee = amount * feeBps / 10000;
        super._update(from, to, amount - fee);
        super._update(from, feeRecipient, fee);
    }
}
