// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @title MiniAMMTWAP (STAR TASK: MiniAMM + Uniswap-V2-style TWAP price oracle) — a constant-product market maker (Uniswap V2 idea) for ONE pair of tokens (STUDENT STARTER)
/// @notice x * y = k. Liquidity providers deposit both tokens and receive LP shares (this contract IS the LP token).
///         Traders swap one token for the other and pay a 0.3% fee that stays in the pool.
contract MiniAMMTWAP is ERC20, ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ============================================================
    //  PROVIDED PART (identical to the student starter file)
    // ============================================================
    uint256 public constant MINIMUM_LIQUIDITY = 1000;   // shares locked forever at the first deposit
    address public constant DEAD = address(0xdEaD);     // where the locked shares live
    uint256 public constant FEE_NUMERATOR = 997;        // 0.3% fee  ->  trader keeps 997/1000 of the input
    uint256 public constant FEE_DENOMINATOR = 1000;

    IERC20 public immutable tokenA;
    IERC20 public immutable tokenB;
    uint256 public reserveA;    // the pool's INTERNAL accounting of tokenA (not balanceOf!)
    uint256 public reserveB;

    event LiquidityAdded(address indexed provider, uint256 amountA, uint256 amountB, uint256 shares);
    event LiquidityRemoved(address indexed provider, uint256 amountA, uint256 amountB, uint256 shares);
    event Swap(address indexed sender, address indexed tokenIn, uint256 amountIn, uint256 amountOut, address indexed to);

    constructor(IERC20 a, IERC20 b) ERC20("MiniAMM LP", "MLP") {
        require(address(a) != address(0) && address(b) != address(0), "zero token");
        require(address(a) != address(b), "identical tokens");
        tokenA = a;
        tokenB = b;
    }

    // ============================================================
    //  YOUR CODE STARTS HERE
    // ============================================================

    // ------------------------------------------------------------
    // STEP 1 — pure math
    // ------------------------------------------------------------

    /// @notice Given an amount of one token, returns the amount of the other token that keeps the pool ratio.
    /// @dev `amountIn * reserveOut / reserveIn`. Multiplies BEFORE dividing (no precision loss), rounds down.
    /// @param amountIn   Amount of the first token (must be > 0).
    /// @param reserveIn  Reserve of the first token (must be > 0).
    /// @param reserveOut Reserve of the second token (must be > 0).
    /// @return The equivalent amount of the second token.
    function quote(uint256 amountIn, uint256 reserveIn, uint256 reserveOut) public pure returns (uint256) {
        require(amountIn > 0, "zero amount");
        require(reserveIn > 0 && reserveOut > 0, "zero reserves");
        return (amountIn * reserveOut) / reserveIn;
    }

    /// @notice Output amount for an exact input, after the 0.3% fee (Uniswap V2 formula).
    /// @dev inWithFee = amountIn*997; out = inWithFee*reserveOut / (reserveIn*1000 + inWithFee). Rounds down
    ///      (in favour of the pool). May legitimately return 0 for dust inputs; callers decide what to do.
    /// @param amountIn   Exact amount the trader pays in (must be > 0).
    /// @param reserveIn  Reserve of the token being paid in (must be > 0).
    /// @param reserveOut Reserve of the token being paid out (must be > 0).
    /// @return amountOut Amount of the output token. Always strictly less than `reserveOut`.
    function getAmountOut(uint256 amountIn, uint256 reserveIn, uint256 reserveOut)
        public
        pure
        returns (uint256 amountOut)
    {
        require(amountIn > 0, "zero input");
        require(reserveIn > 0 && reserveOut > 0, "zero reserves");
        uint256 inWithFee = amountIn * FEE_NUMERATOR;
        amountOut = (inWithFee * reserveOut) / (reserveIn * FEE_DENOMINATOR + inWithFee);
    }

    // ------------------------------------------------------------
    // STEP 2 — add liquidity
    // ------------------------------------------------------------

    /// @notice Deposit both tokens and receive LP shares. The caller must `approve` both tokens first.
    /// @dev First deposit sets the price: total = sqrt(a*b); MINIMUM_LIQUIDITY of it is locked at DEAD, the rest
    ///      goes to the caller. Later deposits keep the pool ratio: only the *used* amounts are pulled, the
    ///      excess stays with the caller. Shares = min(usedA*supply/reserveA, usedB*supply/reserveB) (rounds down).
    ///      State is updated before the token pulls (checks -> effects -> interactions) and the function is
    ///      `nonReentrant`.
    /// @param amountADesired Maximum amount of tokenA the caller is willing to deposit (> 0).
    /// @param amountBDesired Maximum amount of tokenB the caller is willing to deposit (> 0).
    /// @param minShares      Slippage guard: revert if fewer shares than this would be received.
    /// @return usedA  Amount of tokenA actually taken.
    /// @return usedB  Amount of tokenB actually taken.
    /// @return shares LP shares minted to the caller (the locked MINIMUM_LIQUIDITY is NOT included).
    function addLiquidity(uint256 amountADesired, uint256 amountBDesired, uint256 minShares)
        external
        nonReentrant
        returns (uint256 usedA, uint256 usedB, uint256 shares)
    {
        // ---- checks / calculation ----
        require(amountADesired > 0 && amountBDesired > 0, "zero amount");

        uint256 supply = totalSupply();
        bool first = supply == 0;

        if (first) {
            usedA = amountADesired;
            usedB = amountBDesired;
            uint256 total = Math.sqrt(usedA * usedB);
            require(total > MINIMUM_LIQUIDITY, "insufficient initial liquidity");
            shares = total - MINIMUM_LIQUIDITY;
        } else {
            uint256 optimalB = quote(amountADesired, reserveA, reserveB);
            if (optimalB <= amountBDesired) {
                usedA = amountADesired;
                usedB = optimalB;
            } else {
                uint256 optimalA = quote(amountBDesired, reserveB, reserveA);
                usedA = optimalA;
                usedB = amountBDesired;
            }
            shares = Math.min((usedA * supply) / reserveA, (usedB * supply) / reserveB);
        }

        require(shares > 0, "zero shares");
        require(shares >= minShares, "slippage: shares");

        // ---- effects ----
        _updateOracle(); // accumulate price BEFORE the reserves change
        if (first) _mint(DEAD, MINIMUM_LIQUIDITY);
        _mint(msg.sender, shares);
        reserveA += usedA;
        reserveB += usedB;

        // ---- interactions (only the USED amounts are pulled) ----
        tokenA.safeTransferFrom(msg.sender, address(this), usedA);
        tokenB.safeTransferFrom(msg.sender, address(this), usedB);

        emit LiquidityAdded(msg.sender, usedA, usedB, shares);
    }

    // ------------------------------------------------------------
    // STEP 3 — remove liquidity
    // ------------------------------------------------------------

    /// @notice Burn LP shares and withdraw the proportional part of both reserves.
    /// @dev amount = shares * reserve / totalSupply (rounds down, so the pool never pays out extra). Reverts if any
    ///      amount rounds to 0. The locked MINIMUM_LIQUIDITY shares can never be withdrawn, so the pool can never
    ///      be fully drained. Reserves are reduced before tokens leave the contract.
    /// @param shares     LP shares to burn (> 0).
    /// @param minAmountA Slippage guard for tokenA.
    /// @param minAmountB Slippage guard for tokenB.
    /// @return amountA Amount of tokenA sent to the caller.
    /// @return amountB Amount of tokenB sent to the caller.
    function removeLiquidity(uint256 shares, uint256 minAmountA, uint256 minAmountB)
        external
        nonReentrant
        returns (uint256 amountA, uint256 amountB)
    {
        // ---- checks ----
        require(shares > 0, "zero shares");
        uint256 supply = totalSupply(); // BEFORE burning: the ratio must use the old supply
        amountA = (shares * reserveA) / supply;
        amountB = (shares * reserveB) / supply;
        require(amountA > 0 && amountB > 0, "zero amount out");
        require(amountA >= minAmountA, "slippage: A");
        require(amountB >= minAmountB, "slippage: B");

        // ---- effects ----
        _updateOracle(); // accumulate price BEFORE the reserves change
        _burn(msg.sender, shares); // reverts by itself if the caller owns fewer shares
        reserveA -= amountA;
        reserveB -= amountB;

        // ---- interactions ----
        tokenA.safeTransfer(msg.sender, amountA);
        tokenB.safeTransfer(msg.sender, amountB);

        emit LiquidityRemoved(msg.sender, amountA, amountB, shares);
    }

    // ------------------------------------------------------------
    // STEP 4 — swap
    // ------------------------------------------------------------

    /// @notice Swap an exact amount of one pool token for the other. The caller must `approve` `tokenIn` first.
    /// @dev 0.3% fee stays in the pool, so k = reserveA*reserveB never decreases. Reserves are updated BEFORE any
    ///      token moves (checks -> effects -> interactions) and the function is `nonReentrant`.
    /// @param tokenIn      The token being sold: must be `tokenA` or `tokenB`.
    /// @param amountIn     Exact amount of `tokenIn` pulled from the caller (> 0).
    /// @param minAmountOut Slippage guard: revert if the output would be smaller.
    /// @param to           Recipient of the output tokens (non-zero).
    /// @return amountOut   Amount of the other token sent to `to`.
    function swap(IERC20 tokenIn, uint256 amountIn, uint256 minAmountOut, address to)
        external
        nonReentrant
        returns (uint256 amountOut)
    {
        // ---- checks ----
        bool aIn = address(tokenIn) == address(tokenA);
        require(aIn || address(tokenIn) == address(tokenB), "invalid token");
        require(to != address(0), "zero recipient");
        require(reserveA > 0 && reserveB > 0, "no liquidity");
        require(amountIn > 0, "zero input");

        (uint256 reserveIn, uint256 reserveOut) = aIn ? (reserveA, reserveB) : (reserveB, reserveA);
        amountOut = getAmountOut(amountIn, reserveIn, reserveOut);
        require(amountOut > 0, "zero output");
        require(amountOut >= minAmountOut, "slippage: out");

        // ---- effects ----
        _updateOracle(); // accumulate price BEFORE the reserves change
        if (aIn) {
            reserveA = reserveIn + amountIn;
            reserveB = reserveOut - amountOut;
        } else {
            reserveB = reserveIn + amountIn;
            reserveA = reserveOut - amountOut;
        }

        // ---- interactions ----
        tokenIn.safeTransferFrom(msg.sender, address(this), amountIn);
        (aIn ? tokenB : tokenA).safeTransfer(to, amountOut);

        emit Swap(msg.sender, address(tokenIn), amountIn, amountOut, to);
    }

    // ------------------------------------------------------------
    // STEP 5 — security: nonReentrant on every state-changing function + checks-effects-interactions ordering.
    // ------------------------------------------------------------

    // ------------------------------------------------------------
    // BONUS 1 — getAmountIn
    // ------------------------------------------------------------

    /// @notice Input amount needed to receive exactly `amountOut` (inverse of {getAmountOut}).
    /// @dev reserveIn*amountOut*1000 / ((reserveOut-amountOut)*997) + 1. The `+ 1` rounds UP, in favour of the pool.
    /// @param amountOut  Desired output (> 0 and < reserveOut).
    /// @param reserveIn  Reserve of the token being paid in (> 0).
    /// @param reserveOut Reserve of the token being paid out.
    /// @return Required input amount.
    function getAmountIn(uint256 amountOut, uint256 reserveIn, uint256 reserveOut) public pure returns (uint256) {
        require(amountOut > 0, "zero output");
        require(reserveIn > 0 && reserveOut > 0, "zero reserves");
        require(amountOut < reserveOut, "insufficient liquidity");
        uint256 numerator = reserveIn * amountOut * FEE_DENOMINATOR;
        uint256 denominator = (reserveOut - amountOut) * FEE_NUMERATOR;
        return numerator / denominator + 1;
    }

    // ------------------------------------------------------------
    // BONUS 2 — donations
    // ------------------------------------------------------------

    /// @notice Accept tokens that were sent straight to the pool: reserves := real balances. Callable by anyone.
    /// @dev Donated tokens become part of the pool and benefit all LPs.
    function sync() external nonReentrant {
        _updateOracle();
        reserveA = tokenA.balanceOf(address(this));
        reserveB = tokenB.balanceOf(address(this));
    }

    /// @notice Send any tokens that exceed the internal reserves (e.g. donations) to `to`. Reserves are untouched.
    /// @dev Callable by anyone; harmless because it only moves tokens the accounting does not own.
    /// @param to Recipient of the surplus (non-zero).
    function skim(address to) external nonReentrant {
        require(to != address(0), "zero recipient");
        uint256 balA = tokenA.balanceOf(address(this));
        uint256 balB = tokenB.balanceOf(address(this));
        if (balA > reserveA) tokenA.safeTransfer(to, balA - reserveA);
        if (balB > reserveB) tokenB.safeTransfer(to, balB - reserveB);
    }

    // ============================================================
    //  STAR TASK — TWAP ORACLE (same idea as Uniswap V2)
    // ============================================================
    // Every time reserves are about to change we add  (price * seconds since last update)  to a running sum.
    // The average price over any period is then  (sum_now - sum_before) / (time_now - time_before).
    // An attacker would have to keep a manipulated price for the WHOLE period (and pay arbitrage losses),
    // so a time-weighted average is much harder to manipulate than the spot price reserveB/reserveA.

    uint256 public constant PRICE_PRECISION = 1e18; // prices are fixed-point numbers scaled by 1e18
    uint256 public constant PERIOD = 30 minutes; // minimum length of one averaging window

    /// @notice Cumulative price of tokenA measured in tokenB: sum of (reserveB * 1e18 / reserveA) * seconds.
    uint256 public price0CumulativeLast;
    /// @notice Cumulative price of tokenB measured in tokenA.
    uint256 public price1CumulativeLast;
    /// @notice Timestamp (mod 2^32) of the last cumulative update.
    uint32 public blockTimestampLast;

    struct Observation {
        uint256 price0Cumulative;
        uint256 price1Cumulative;
        uint32 timestamp;
    }

    /// @notice Start of the current averaging window.
    Observation public observation;
    /// @notice Average price of tokenA in tokenB (1e18 fixed point) over the last finished window.
    uint256 public price0Average;
    /// @notice Average price of tokenB in tokenA (1e18 fixed point) over the last finished window.
    uint256 public price1Average;

    event OracleUpdated(uint256 price0Average, uint256 price1Average, uint32 windowSeconds);

    /// @dev Called right BEFORE reserves change: adds price * elapsed to the cumulatives. Overflow is fine
    ///      (wraps) because only DIFFERENCES of cumulatives are ever used.
    function _updateOracle() private {
        uint32 ts = uint32(block.timestamp);
        uint32 elapsed;
        unchecked {
            elapsed = ts - blockTimestampLast;
        }
        if (elapsed > 0 && reserveA > 0 && reserveB > 0) {
            unchecked {
                price0CumulativeLast += (reserveB * PRICE_PRECISION / reserveA) * elapsed;
                price1CumulativeLast += (reserveA * PRICE_PRECISION / reserveB) * elapsed;
            }
        }
        blockTimestampLast = ts;
    }

    /// @notice Cumulative prices as they would be if updated right now (includes the not yet booked time).
    /// @return price0Cumulative Cumulative price of tokenA in tokenB.
    /// @return price1Cumulative Cumulative price of tokenB in tokenA.
    function currentCumulativePrices() public view returns (uint256 price0Cumulative, uint256 price1Cumulative) {
        price0Cumulative = price0CumulativeLast;
        price1Cumulative = price1CumulativeLast;
        uint32 ts = uint32(block.timestamp);
        uint32 elapsed;
        unchecked {
            elapsed = ts - blockTimestampLast;
        }
        if (elapsed > 0 && reserveA > 0 && reserveB > 0) {
            unchecked {
                price0Cumulative += (reserveB * PRICE_PRECISION / reserveA) * elapsed;
                price1Cumulative += (reserveA * PRICE_PRECISION / reserveB) * elapsed;
            }
        }
    }

    /// @notice Closes the current averaging window and stores the average prices. The very first call only
    ///         opens the first window. Later calls revert until PERIOD seconds have passed. Callable by anyone.
    function updateOracle() external nonReentrant {
        (uint256 c0, uint256 c1) = currentCumulativePrices();
        uint32 ts = uint32(block.timestamp);

        if (observation.timestamp == 0) {
            observation = Observation(c0, c1, ts);
            return;
        }

        uint32 elapsed;
        unchecked {
            elapsed = ts - observation.timestamp;
        }
        require(elapsed >= PERIOD, "period not elapsed");

        unchecked {
            price0Average = (c0 - observation.price0Cumulative) / elapsed;
            price1Average = (c1 - observation.price1Cumulative) / elapsed;
        }
        observation = Observation(c0, c1, ts);
        emit OracleUpdated(price0Average, price1Average, elapsed);
    }

    /// @notice How much of the other token `amountIn` of `tokenIn` was worth on average over the last finished window.
    /// @param tokenIn  tokenA or tokenB.
    /// @param amountIn Amount of `tokenIn`.
    /// @return amountOut Time-weighted-average-price equivalent in the other token (no fee, no price impact).
    function consult(IERC20 tokenIn, uint256 amountIn) external view returns (uint256 amountOut) {
        if (address(tokenIn) == address(tokenA)) {
            require(price0Average > 0, "no price yet");
            amountOut = (amountIn * price0Average) / PRICE_PRECISION;
        } else if (address(tokenIn) == address(tokenB)) {
            require(price1Average > 0, "no price yet");
            amountOut = (amountIn * price1Average) / PRICE_PRECISION;
        } else {
            revert("invalid token");
        }
    }
}
