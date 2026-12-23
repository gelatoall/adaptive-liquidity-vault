// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IUniswapV2Pair, IUniswapV2Router} from "../../src/interfaces/IUniswapV2.sol";
import {AdaptiveLPVault} from "../../src/vault/AdaptiveLPVault.sol";
import {MockERC20} from "./MockTokens.sol";

// ============================================
// Uniswap V2 Pair
// ============================================

/// @title MockUniswapV2Pair
/// @notice Minimal LP token and reserve container used to emulate a Uniswap V2 pair.
contract MockUniswapV2Pair is ERC20, IUniswapV2Pair {
    address public token0;
    address public token1;

    uint112 public reserve0;
    uint112 public reserve1;
    uint32 public blockTimeStampLast;

    uint256 public price0CumulativeLast;
    uint256 public price1CumulativeLast;

    /// @param _token0 Address exposed as pair token0.
    /// @param _token1 Address exposed as pair token1.
    constructor(address _token0, address _token1) ERC20("Mock V2 LP", "MV2LP"){
        token0 = _token0;
        token1 = _token1;
    }

    /// @notice Returns the LP token balance for an account.
    /// @param account Address whose LP balance is queried.
    function balanceOf(address account) public view override(ERC20, IUniswapV2Pair) returns (uint256) {
        return super.balanceOf(account);
    }

    /// @notice Returns the total LP supply.
    function totalSupply() public view override(ERC20, IUniswapV2Pair) returns (uint256) {
        return super.totalSupply();
    }

    /// @notice Sets mocked pair reserves.
    /// @param _reserve0 Mock reserve for pair token0.
    /// @param _reserve1 Mock reserve for pair token1.
    function setReserves(uint112 _reserve0, uint112 _reserve1) external {
        reserve0 = _reserve0;
        reserve1 = _reserve1;
        blockTimeStampLast = uint32(block.timestamp);
    }

    /// @notice Returns the mocked pair reserves and last update timestamp.
    function getReserves() external view returns (uint112, uint112, uint32) {
        return (reserve0, reserve1, blockTimeStampLast);
    }

    function setCumulativePrices(uint256 _price0CumulativeLast, uint256 _price1CumulativeLast) external {
        price0CumulativeLast = _price0CumulativeLast;
        price1CumulativeLast = _price1CumulativeLast;
    }

    /// @notice Mints LP tokens to the target account.
    /// @param to Recipient of the LP tokens.
    /// @param amount Raw LP amount to mint.
    function mintLp(address to, uint256 amount) external {
        _mint(to, amount);
    }

    /// @notice Burns LP tokens from the target account.
    /// @param from Account whose LP balance is reduced.
    /// @param amount Raw LP amount to burn.
    function burnLp(address from, uint256 amount) external {
        _burn(from, amount);
    }
}

// ============================================
// Uniswap V2 Router
// ============================================

/// @title MockUniswapV2Router
/// @notice Configurable router mock used to script add/remove liquidity results.
contract MockUniswapV2Router is IUniswapV2Router {
    MockUniswapV2Pair private immutable pair;

    AdaptiveLPVault private reentryVault;

    uint256 public nextAmountAUsed;
    uint256 public nextAmountBUsed;
    uint256 public nextLiquidityMinted;

    uint256 public nextAmountAOut;
    uint256 public nextAmountBOut;

    uint256 public lastAddAmountAMin;
    uint256 public lastAddAmountBMin;
    uint256 public lastAddDeadline;

    uint256 public lastRemoveAmountAMin;
    uint256 public lastRemoveAmountBMin;
    uint256 public lastRemoveDeadline;

    /// @notice Whether the mock should revert remove-liquidity calls.
    bool public revertOnRemoveLiquidity;

    /// @notice Simulated venue failure used by emergency-exit isolation tests.
    error MockRemoveLiquidityFailed();

    /// @param _pair LP token contract minted and burned by the router mock.
    constructor(MockUniswapV2Pair _pair) {
        pair = _pair;
    }

    /// @notice Configures the vault callback attempted during addLiquidity.
    function setReentryVault(AdaptiveLPVault _vault) external {
        reentryVault = _vault;
    }

    /// @notice Configures whether removeLiquidity should revert.
    function setRevertOnRemoveLiquidity(bool enabled) external {
        revertOnRemoveLiquidity = enabled;
    }

    /// @notice Configures the next `addLiquidity` return values.
    /// @param amountAUsed Amount of tokenA reported as used.
    /// @param amountBUsed Amount of tokenB reported as used.
    /// @param liquidityMinted LP tokens reported as minted.
    function setNextAddLiquidityResult(
        uint256 amountAUsed,
        uint256 amountBUsed,
        uint256 liquidityMinted
    ) external {
        nextAmountAUsed = amountAUsed;
        nextAmountBUsed = amountBUsed;
        nextLiquidityMinted = liquidityMinted;
    }

    /// @notice Configures the next `removeLiquidity` return values.
    /// @param amountAOut Amount of tokenA reported as returned.
    /// @param amountBOut Amount of tokenB reported as returned.
    function setNextRemoveLiquidityResult(
        uint256 amountAOut,
        uint256 amountBOut
    ) external {
        nextAmountAOut = amountAOut;
        nextAmountBOut = amountBOut;
    }

    /// @inheritdoc IUniswapV2Router
    function addLiquidity(
        address token0,
        address token1,
        uint256,
        uint256,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) external override returns (uint256 amountA, uint256 amountB, uint256 liquidity) {
        _attemptVaultReentry();

        lastAddAmountAMin = amountAMin;
        lastAddAmountBMin = amountBMin;
        lastAddDeadline = deadline;

        amountA = nextAmountAUsed;
        amountB = nextAmountBUsed;
        liquidity = nextLiquidityMinted;
        if (amountA > 0) {
            MockERC20(token0).transferFrom(msg.sender, address(pair), amountA);
        }
        if (amountB > 0) {
            MockERC20(token1).transferFrom(msg.sender, address(pair), amountB);
        }
        if (liquidity > 0) {
            pair.mintLp(to, liquidity);
        }
    }

    /// @inheritdoc IUniswapV2Router
    function removeLiquidity(
        address tokenA,
        address tokenB,
        uint256 liquidity,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) external override returns (uint256 amountA, uint256 amountB) {
        if (revertOnRemoveLiquidity) {
            revert MockRemoveLiquidityFailed();
        }

        lastRemoveAmountAMin = amountAMin;
        lastRemoveAmountBMin = amountBMin;
        lastRemoveDeadline = deadline;

        if (liquidity > 0) {
            pair.burnLp(msg.sender, liquidity);
        }

        amountA = nextAmountAOut;
        amountB = nextAmountBOut;

        if (amountA > 0) {
            MockERC20(tokenA).mint(to, amountA);
        }

        if (amountB > 0) {
            MockERC20(tokenB).mint(to, amountB);
        }
    }

    /// @dev Invokes the configured callback to simulate a malicious router reentry.
    function _attemptVaultReentry() internal {
        if (address(reentryVault) == address(0)) return;

        reentryVault.accrueManagementFee();
    }
}
