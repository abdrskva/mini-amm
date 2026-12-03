// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MiniAMM} from "../src/MiniAMM.sol";
import {MockERC20} from "./Mocks.sol";

/// @dev Performs random swaps in both directions and checks k after EVERY swap.
contract SwapHandler is Test {
    MiniAMM public pool;
    MockERC20 public a;
    MockERC20 public b;
    uint256 public lastK;
    bool public violated;
    uint256 public okSwaps;

    constructor(MiniAMM p, MockERC20 _a, MockERC20 _b) {
        pool = p;
        a = _a;
        b = _b;
        a.mint(address(this), type(uint128).max);
        b.mint(address(this), type(uint128).max);
        a.approve(address(p), type(uint256).max);
        b.approve(address(p), type(uint256).max);
        lastK = p.reserveA() * p.reserveB();
    }

    function swap(bool aToB, uint256 amount) external {
        amount = bound(amount, 1, 1e24);
        IERC20 tokenIn = IERC20(address(aToB ? a : b));
        try pool.swap(tokenIn, amount, 0, address(this)) returns (uint256) {
            okSwaps++;
        } catch {
            return; // dust swaps legitimately revert
        }
        uint256 k = pool.reserveA() * pool.reserveB();
        if (k < lastK) violated = true;
        lastK = k;
    }
}

contract MiniAMMInvariantTest is Test {
    MockERC20 a;
    MockERC20 b;
    MiniAMM pool;
    SwapHandler handler;
    uint256 initialK;

    function setUp() public {
        a = new MockERC20("A", "A");
        b = new MockERC20("B", "B");
        pool = new MiniAMM(IERC20(address(a)), IERC20(address(b)));
        a.mint(address(this), 1e24);
        b.mint(address(this), 4e24);
        a.approve(address(pool), type(uint256).max);
        b.approve(address(pool), type(uint256).max);
        pool.addLiquidity(1e24, 4e24, 0);
        initialK = pool.reserveA() * pool.reserveB();

        handler = new SwapHandler(pool, a, b);
        targetContract(address(handler));
        bytes4[] memory selectors = new bytes4[](1);
        selectors[0] = SwapHandler.swap.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    /// @notice After any sequence of swaps, reserveA * reserveB never decreases.
    function invariant_kNeverDecreases() public view {
        assertFalse(handler.violated());
        assertGe(pool.reserveA() * pool.reserveB(), initialK);
    }

    /// @notice The pool always holds at least what its books say (no hidden debt).
    function invariant_balancesCoverReserves() public view {
        assertGe(a.balanceOf(address(pool)), pool.reserveA());
        assertGe(b.balanceOf(address(pool)), pool.reserveB());
    }
}
