// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MiniAMM} from "../src/MiniAMM.sol";
import {MockERC20, CallbackToken} from "./Mocks.sol";

contract MiniAMMTest is Test {
    MockERC20 a;
    MockERC20 b;
    MiniAMM pool;

    address alice = address(0xA11CE); // liquidity provider
    address bob = address(0xB0B); // trader / second LP
    address carol = address(0xCA201); // has tokens but NO approvals
    address constant DEAD = address(0xdEaD);

    uint256 constant BIG = 1e30;

    function setUp() public {
        a = new MockERC20("Token A", "A");
        b = new MockERC20("Token B", "B");
        pool = new MiniAMM(IERC20(address(a)), IERC20(address(b)));
        _fund(alice);
        _fund(bob);
        a.mint(carol, BIG);
        b.mint(carol, BIG);
    }

    function _fund(address who) internal {
        a.mint(who, BIG);
        b.mint(who, BIG);
        vm.startPrank(who);
        a.approve(address(pool), type(uint256).max);
        b.approve(address(pool), type(uint256).max);
        vm.stopPrank();
    }

    /// @dev alice seeds the pool with 1_000_000 A / 4_000_000 B (the example from the task).
    function _seed() internal {
        vm.prank(alice);
        pool.addLiquidity(1_000_000, 4_000_000, 0);
    }

    // ---------------------------------------------------------------- Step 1: math

    function test_getAmountOut_smallExample() public view {
        assertEq(pool.getAmountOut(100, 1000, 1000), 90);
    }

    function test_getAmountOut_handComputedVectors() public view {
        // every number below was computed separately (python, integer arithmetic)
        assertEq(pool.getAmountOut(100_000, 1_000_000, 4_000_000), 362_644);
        assertEq(pool.getAmountOut(1000, 10_000, 5000), 453);
        assertEq(pool.getAmountOut(5000, 20_000, 20_000), 3990);
        assertEq(pool.getAmountOut(1000, 1000, 1_000_000), 499_248);
        assertEq(pool.getAmountOut(1e18, 100e18, 200e18), 1_974_316_068_794_122_597);
    }

    function test_getAmountOut_dustRoundsToZeroWithoutRevert() public view {
        assertEq(pool.getAmountOut(1, 1000, 1000), 0);
        assertEq(pool.getAmountOut(1, 3, 3), 0);
    }

    function test_math_revertsOnZeroInputsOrReserves() public {
        vm.expectRevert();
        pool.getAmountOut(0, 1000, 1000);
        vm.expectRevert();
        pool.getAmountOut(1, 0, 1000);
        vm.expectRevert();
        pool.getAmountOut(1, 1000, 0);
        vm.expectRevert();
        pool.quote(0, 1000, 1000);
        vm.expectRevert();
        pool.quote(1, 0, 1000);
    }

    function test_quote() public view {
        assertEq(pool.quote(500_000, 1_000_000, 4_000_000), 2_000_000);
        assertEq(pool.quote(7, 3, 10), 23); // 70/3 rounds down
    }

    // ---------------------------------------------------------------- Step 2: addLiquidity

    function test_firstDeposit_locksMinimumLiquidity() public {
        vm.prank(alice);
        (uint256 usedA, uint256 usedB, uint256 shares) = pool.addLiquidity(1_000_000, 4_000_000, 1_999_000);

        assertEq(usedA, 1_000_000);
        assertEq(usedB, 4_000_000);
        assertEq(shares, 1_999_000); // sqrt(4e12) = 2e6, minus 1000 locked
        assertEq(pool.balanceOf(alice), 1_999_000);
        assertEq(pool.balanceOf(DEAD), 1000);
        assertEq(pool.totalSupply(), 2_000_000);
        assertEq(pool.reserveA(), 1_000_000);
        assertEq(pool.reserveB(), 4_000_000);
        assertEq(a.balanceOf(address(pool)), 1_000_000);
    }

    function test_firstDeposit_tooSmallReverts() public {
        vm.prank(alice);
        vm.expectRevert(); // sqrt(1000*1000) = 1000, not > MINIMUM_LIQUIDITY
        pool.addLiquidity(1000, 1000, 0);
    }

    function test_addLiquidity_zeroAmountReverts() public {
        vm.startPrank(alice);
        vm.expectRevert();
        pool.addLiquidity(0, 1000, 0);
        vm.expectRevert();
        pool.addLiquidity(1000, 0, 0);
        vm.stopPrank();
    }

    function test_secondDeposit_proportional() public {
        _seed();
        vm.prank(bob);
        (uint256 usedA, uint256 usedB, uint256 shares) = pool.addLiquidity(500_000, 2_000_000, 0);
        assertEq(usedA, 500_000);
        assertEq(usedB, 2_000_000);
        assertEq(shares, 1_000_000); // 500k * 2e6 / 1e6
        assertEq(pool.reserveA(), 1_500_000);
        assertEq(pool.reserveB(), 6_000_000);
    }

    function test_unbalancedDeposit_excessOfAStaysWithCaller() public {
        _seed();
        uint256 balA = a.balanceOf(bob);
        uint256 balB = b.balanceOf(bob);
        vm.prank(bob);
        // wants 1M A + 1M B, but the pool ratio is 1:4 -> B is the limit: needs only 250k A for 1M B
        (uint256 usedA, uint256 usedB, uint256 shares) = pool.addLiquidity(1_000_000, 1_000_000, 0);
        assertEq(usedA, 250_000);
        assertEq(usedB, 1_000_000);
        assertEq(shares, 500_000);
        assertEq(balA - a.balanceOf(bob), 250_000); // NOT 1_000_000
        assertEq(balB - b.balanceOf(bob), 1_000_000);
    }

    function test_unbalancedDeposit_excessOfBStaysWithCaller() public {
        _seed();
        uint256 balB = b.balanceOf(bob);
        vm.prank(bob);
        (uint256 usedA, uint256 usedB,) = pool.addLiquidity(500_000, 3_000_000, 0);
        assertEq(usedA, 500_000);
        assertEq(usedB, 2_000_000);
        assertEq(balB - b.balanceOf(bob), 2_000_000); // NOT 3_000_000
    }

    function test_addLiquidity_minSharesReverts() public {
        _seed();
        vm.prank(bob);
        vm.expectRevert();
        pool.addLiquidity(500_000, 2_000_000, 1_000_001);
    }

    // ---------------------------------------------------------------- Step 3: removeLiquidity

    function test_removeLiquidity_partial() public {
        _seed();
        vm.prank(alice);
        (uint256 outA, uint256 outB) = pool.removeLiquidity(1_000_000, 500_000, 2_000_000);
        assertEq(outA, 500_000);
        assertEq(outB, 2_000_000);
        assertEq(pool.reserveA(), 500_000);
        assertEq(pool.reserveB(), 2_000_000);
        assertEq(pool.balanceOf(alice), 999_000);
    }

    function test_removeLiquidity_lastProviderCannotTakeLockedShares() public {
        _seed();
        vm.startPrank(alice);
        (uint256 outA, uint256 outB) = pool.removeLiquidity(1_999_000, 0, 0);
        assertEq(outA, 999_500);
        assertEq(outB, 3_998_000);
        // the 1000 locked shares still own a slice of the pool
        assertEq(pool.totalSupply(), 1000);
        assertEq(pool.reserveA(), 500);
        assertEq(pool.reserveB(), 2000);
        // alice has nothing left to burn
        vm.expectRevert();
        pool.removeLiquidity(1, 0, 0);
        vm.stopPrank();
        // pool is still alive: a trade works
        vm.prank(bob);
        assertGt(pool.swap(IERC20(address(a)), 100, 0, bob), 0);
    }

    function test_removeLiquidity_reverts() public {
        _seed();
        vm.startPrank(alice);
        vm.expectRevert();
        pool.removeLiquidity(0, 0, 0); // zero shares
        vm.expectRevert();
        pool.removeLiquidity(1_000_000, 500_001, 0); // A below min
        vm.expectRevert();
        pool.removeLiquidity(1_000_000, 0, 2_000_001); // B below min
        vm.expectRevert();
        pool.removeLiquidity(1_999_001, 0, 0); // more than owned
        vm.stopPrank();
        vm.prank(bob);
        vm.expectRevert();
        pool.removeLiquidity(1, 0, 0); // bob owns nothing
    }

    function test_removeLiquidity_amountRoundingToZeroReverts() public {
        _seed();
        vm.prank(alice);
        vm.expectRevert();
        pool.removeLiquidity(1, 0, 0); // 1 * 1_000_000 / 2_000_000 = 0
    }

    // ---------------------------------------------------------------- Step 4: swap

    function test_swap_AtoB_taskExample() public {
        _seed();
        uint256 kBefore = pool.reserveA() * pool.reserveB();
        vm.prank(bob);
        uint256 out = pool.swap(IERC20(address(a)), 100_000, 362_644, bob);
        assertEq(out, 362_644);
        assertEq(pool.reserveA(), 1_100_000);
        assertEq(pool.reserveB(), 3_637_356);
        assertEq(pool.reserveA() * pool.reserveB(), 4_001_091_600_000);
        assertGt(pool.reserveA() * pool.reserveB(), kBefore);
    }

    function test_swap_BtoA() public {
        _seed();
        vm.prank(bob);
        uint256 out = pool.swap(IERC20(address(b)), 400_000, 0, bob);
        assertEq(out, 90_661);
        assertEq(pool.reserveA(), 909_339);
        assertEq(pool.reserveB(), 4_400_000);
    }

    function test_swap_minAmountOutReverts() public {
        _seed();
        vm.prank(bob);
        vm.expectRevert();
        pool.swap(IERC20(address(a)), 100_000, 362_645, bob);
    }

    function test_swap_sendsToRecipient() public {
        _seed();
        address rcpt = address(0x1234);
        vm.prank(bob);
        pool.swap(IERC20(address(a)), 100_000, 0, rcpt);
        assertEq(b.balanceOf(rcpt), 362_644);
    }

    function test_swap_invalidArgumentsRevert() public {
        // no liquidity yet
        vm.prank(bob);
        vm.expectRevert();
        pool.swap(IERC20(address(a)), 100, 0, bob);

        _seed();
        MockERC20 other = new MockERC20("X", "X");
        vm.startPrank(bob);
        vm.expectRevert();
        pool.swap(IERC20(address(other)), 100, 0, bob); // not a pool token
        vm.expectRevert();
        pool.swap(IERC20(address(a)), 100, 0, address(0)); // zero recipient
        vm.expectRevert();
        pool.swap(IERC20(address(a)), 0, 0, bob); // zero input
        vm.stopPrank();
    }

    function test_swap_dustThatGivesZeroOutputReverts() public {
        vm.prank(alice);
        pool.addLiquidity(1_000_000, 1_000_000, 0);
        vm.prank(bob);
        vm.expectRevert();
        pool.swap(IERC20(address(a)), 1, 0, bob);
    }

    // ---------------------------------------------------------------- Step 5: security

    function test_noApproveRevertsWithoutSideEffects() public {
        _seed();
        uint256 supply = pool.totalSupply();
        vm.startPrank(carol); // has tokens, never approved the pool
        vm.expectRevert();
        pool.addLiquidity(500_000, 2_000_000, 0);
        vm.expectRevert();
        pool.swap(IERC20(address(a)), 100_000, 0, carol);
        vm.stopPrank();
        assertEq(pool.totalSupply(), supply);
        assertEq(pool.reserveA(), 1_000_000);
        assertEq(pool.reserveB(), 4_000_000);
        assertEq(pool.balanceOf(carol), 0);
    }

    function test_reentrancy_swapCallbackIsBlocked() public {
        CallbackToken cb = new CallbackToken();
        MiniAMM pool2 = new MiniAMM(IERC20(address(a)), IERC20(address(cb)));
        a.mint(alice, BIG);
        cb.mint(alice, BIG);
        a.mint(bob, BIG);
        vm.startPrank(alice);
        a.approve(address(pool2), type(uint256).max);
        cb.approve(address(pool2), type(uint256).max);
        pool2.addLiquidity(1_000_000, 1_000_000, 0);
        vm.stopPrank();

        cb.arm(pool2); // from now on, sending `cb` out of the pool triggers pool2.swap(...)
        vm.startPrank(bob);
        a.approve(address(pool2), type(uint256).max);
        vm.expectRevert(); // ReentrancyGuardReentrantCall bubbles up, whole swap is undone
        pool2.swap(IERC20(address(a)), 100_000, 0, bob);
        vm.stopPrank();
        assertEq(pool2.reserveA(), 1_000_000); // nothing changed
        assertEq(pool2.reserveB(), 1_000_000);
    }

    function test_reentrancy_removeLiquidityCallbackIsBlocked() public {
        CallbackToken cb = new CallbackToken();
        MiniAMM pool2 = new MiniAMM(IERC20(address(a)), IERC20(address(cb)));
        a.mint(alice, BIG);
        cb.mint(alice, BIG);
        vm.startPrank(alice);
        a.approve(address(pool2), type(uint256).max);
        cb.approve(address(pool2), type(uint256).max);
        pool2.addLiquidity(1_000_000, 1_000_000, 0);
        cb.arm(pool2);
        vm.expectRevert();
        pool2.removeLiquidity(500_000, 0, 0);
        vm.stopPrank();
    }

    function test_donationDoesNotMovePrice() public {
        _seed();
        uint256 quoteBefore = pool.getAmountOut(100_000, pool.reserveA(), pool.reserveB());
        a.mint(address(pool), 5_000_000); // direct donation, no function call
        b.mint(address(pool), 5_000_000);
        assertEq(pool.reserveA(), 1_000_000);
        assertEq(pool.reserveB(), 4_000_000);
        vm.prank(bob);
        assertEq(pool.swap(IERC20(address(a)), 100_000, 0, bob), quoteBefore);
    }

    // ---------------------------------------------------------------- Bonus 1 / 2

    function test_getAmountIn() public {
        assertEq(pool.getAmountIn(90, 1000, 1000), 100);
        // round trip: paying getAmountIn(x) always yields at least x
        uint256 need = pool.getAmountIn(362_644, 1_000_000, 4_000_000);
        assertGe(pool.getAmountOut(need, 1_000_000, 4_000_000), 362_644);
        vm.expectRevert();
        pool.getAmountIn(0, 1000, 1000);
        vm.expectRevert();
        pool.getAmountIn(1000, 1000, 1000); // amountOut >= reserveOut
        vm.expectRevert();
        pool.getAmountIn(1, 0, 1000);
    }

    function test_sync_absorbsDonation() public {
        _seed();
        a.mint(address(pool), 1000);
        b.mint(address(pool), 4000);
        vm.prank(carol); // anyone can call
        pool.sync();
        assertEq(pool.reserveA(), 1_001_000);
        assertEq(pool.reserveB(), 4_004_000);
    }

    function test_skim_sendsSurplusAndKeepsReserves() public {
        _seed();
        a.mint(address(pool), 1000);
        b.mint(address(pool), 4000);
        address rcpt = address(0x5C1);
        vm.prank(carol);
        pool.skim(rcpt);
        assertEq(a.balanceOf(rcpt), 1000);
        assertEq(b.balanceOf(rcpt), 4000);
        assertEq(pool.reserveA(), 1_000_000);
        assertEq(pool.reserveB(), 4_000_000);
        vm.expectRevert();
        pool.skim(address(0));
    }

    // ---------------------------------------------------------------- fuzz

    /// @dev The output can never drain the pool: getAmountOut(x) < reserveOut for ANY input.
    function testFuzz_getAmountOut_neverExceedsReserve(uint96 x, uint96 rin, uint96 rout) public view {
        x = uint96(bound(x, 1, type(uint96).max));
        rin = uint96(bound(rin, 1, type(uint96).max));
        rout = uint96(bound(rout, 1, type(uint96).max));
        assertLt(pool.getAmountOut(x, rin, rout), rout);
    }

    /// @dev Rounding favours the pool: deposit + immediate withdraw never returns more than was paid in.
    function testFuzz_addThenRemove_neverProfits(uint96 amtA, uint96 amtB) public {
        vm.prank(alice);
        pool.addLiquidity(1e18, 4e18, 0);
        amtA = uint96(bound(amtA, 1e6, 1e24));
        amtB = uint96(bound(amtB, 1e6, 1e24));
        vm.startPrank(bob);
        (uint256 usedA, uint256 usedB, uint256 shares) = pool.addLiquidity(amtA, amtB, 0);
        (uint256 outA, uint256 outB) = pool.removeLiquidity(shares, 0, 0);
        vm.stopPrank();
        assertLe(outA, usedA);
        assertLe(outB, usedB);
    }

    /// @dev Value of one share (in reserve terms) never goes down after a swap.
    function testFuzz_swap_neverDecreasesK(uint96 amountIn, bool aToB) public {
        vm.prank(alice);
        pool.addLiquidity(1e18, 4e18, 0);
        amountIn = uint96(bound(amountIn, 1e6, 1e24));
        uint256 kBefore = pool.reserveA() * pool.reserveB();
        vm.prank(bob);
        pool.swap(IERC20(address(aToB ? a : b)), amountIn, 0, bob);
        assertGe(pool.reserveA() * pool.reserveB(), kBefore);
    }
}
