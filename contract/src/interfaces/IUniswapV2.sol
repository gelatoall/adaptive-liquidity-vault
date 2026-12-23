// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

// ============================================
// Uniswap V2 Pair
// ============================================

interface IUniswapV2Pair {
    /// @notice Returns the first token in the pair.
    /// @return token Address of pair token0.
    function token0() external view returns (address);

    /// @notice Returns the second token in the pair.
    /// @return token Address of pair token1.
    function token1() external view returns (address);

    /// @notice Returns LP token balance of an account.
    /// @param account Address to query.
    /// @return balance LP token balance for the account.
    function balanceOf(address account) external view returns (uint256);

    /// @notice Returns total LP token supply.
    /// @return supply Current LP token total supply.
    function totalSupply() external view returns (uint256);

    /// @notice Returns current pair reserves and last reserve update timestamp.
    /// @return reserve0 Current reserve of pair token0.
    /// @return reserve1 Current reserve of pair token1.
    /// @return blockTimestampLast Timestamp of the last reserve update.
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);

    /// @notice Returns cumulative price for pair token0.
    /// @dev Uses Uniswap V2 cumulative price semantics (`UQ112x112 * time`).
    /// @return cumulativePrice0 Current cumulative price value for pair token0.
    function price0CumulativeLast() external view returns (uint256);

    /// @notice Returns cumulative price for pair token1.
    /// @dev Uses Uniswap V2 cumulative price semantics (`UQ112x112 * time`).
    /// @return cumulativePrice1 Current cumulative price value for pair token1.
    function price1CumulativeLast() external view returns (uint256);
}

// ============================================
// Uniswap V2 Router
// ============================================

interface IUniswapV2Router {
    /// @notice Add liquidity for a token pair
    /// @param tokenA First token in the liquidity pair
    /// @param tokenB Second token in the liquidity pair
    /// @param amountADesired Desired tokenA amount to supply
    /// @param amountBDesired Desired tokenB amount to supply
    /// @param amountAMin Minimum tokenA amount accepted by the router
    /// @param amountBMin Minimum tokenB amount accepted by the router
    /// @param to Recipient of the minted LP tokens
    /// @param deadline Latest valid timestamp for the call
    /// @return amountA Actual tokenA amount supplied
    /// @return amountB Actual tokenB amount supplied
    /// @return liquidity LP tokens minted
    function addLiquidity(
        address tokenA,
        address tokenB,
        uint256 amountADesired,
        uint256 amountBDesired,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) external returns (uint256 amountA, uint256 amountB, uint256 liquidity);

    /// @notice Remove liquidity for a token pair
    /// @param tokenA First token in the liquidity pair
    /// @param tokenB Second token in the liquidity pair
    /// @param liquidity LP token amount to burn
    /// @param amountAMin Minimum tokenA amount expected back
    /// @param amountBMin Minimum tokenB amount expected back
    /// @param to Recipient of the withdrawn underlying tokens
    /// @param deadline Latest valid timestamp for the call
    /// @return amountA Actual tokenA amount returned
    /// @return amountB Actual tokenB amount returned
    function removeLiquidity(
        address tokenA,
        address tokenB,
        uint256 liquidity,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) external returns (uint256 amountA, uint256 amountB);
}