// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MiniAMMTWAP} from "../src/extras/MiniAMMTWAP.sol";
import {MockERC20} from "./Mocks.sol";

contract MiniAMMTWAPTest is Test {
    MockERC20 a;
    MockERC20 b;
    MiniAMMTWAP pool;
    address alice = address(0xA11CE);
    address bob = address(0xB0B);

    function setUp() public {
        a = new MockERC20("A", "A");
        b = new MockERC20("B", "B");
        pool = new MiniAMMTWAP(IERC20(address(a)), IERC20(address(b)));
        _fund(alice);
        _fund(bob);
        vm.prank(alice);
        pool.addLiquidity(1_000_000, 4_000_000, 0); // price of A = 4 B
    }

    function _fund(address who) internal {
        a.mint(who, 1e30);
        b.mint(who, 1e30);
        vm.startPrank(who);
        a.approve(address(pool), type(uint256).max);
        b.approve(address(pool), type(uint256).max);
        vm.stopPrank();
    }

    function test_firstCallOnlyOpensWindow() public {
        pool.updateOracle();
        assertEq(pool.price0Average(), 0);
        vm.expectRevert("no price yet");
        pool.consult(IERC20(address(a)), 1000);
    }

    function test_updateTooEarlyReverts() public {
        pool.updateOracle();
        vm.warp(block.timestamp + 29 minutes);
        vm.expectRevert("period not elapsed");
        pool.updateOracle();
    }

    function test_constantPriceGivesThatPrice() public {
        pool.updateOracle();
        vm.warp(block.timestamp + 30 minutes);
        pool.updateOracle();
        assertEq(pool.price0Average(), 4e18); // 4 B per A
        assertEq(pool.price1Average(), 0.25e18); // 0.25 A per B
        assertEq(pool.consult(IERC20(address(a)), 1000), 4000);
        assertEq(pool.consult(IERC20(address(b)), 4000), 1000);
    }

    function test_averageFollowsPriceAfterSwap() public {
        pool.updateOracle();
        vm.warp(block.timestamp + 30 minutes);
        pool.updateOracle(); // window 1: price 4

        vm.prank(bob);
        pool.swap(IERC20(address(a)), 100_000, 0, bob); // reserves -> 1_100_000 / 3_637_356

        vm.warp(block.timestamp + 30 minutes);
        pool.updateOracle(); // window 2: new price for the whole window
        assertEq(pool.price0Average(), 3_306_687_272_727_272_727); // 3_637_356e18 / 1_100_000
        assertEq(pool.consult(IERC20(address(a)), 1_000_000), 3_306_687);
        assertEq(pool.consult(IERC20(address(b)), 1_000_000), 302_417);
    }

    function test_priceChangeInTheMiddleIsTimeWeighted() public {
        pool.updateOracle();
        vm.warp(block.timestamp + 15 minutes); // 15 min at price 4
        vm.prank(bob);
        pool.swap(IERC20(address(a)), 100_000, 0, bob); // new price 3_306_687_27...
        vm.warp(block.timestamp + 15 minutes); // 15 min at the new price
        pool.updateOracle();
        uint256 expected = (4e18 * 900 + (uint256(3_637_356) * 1e18 / 1_100_000) * 900) / 1800;
        assertEq(pool.price0Average(), expected);
    }

    function test_donationDoesNotMoveTheOracle() public {
        pool.updateOracle();
        a.mint(address(pool), 5_000_000); // direct donation, reserves are internal -> no effect
        vm.warp(block.timestamp + 30 minutes);
        pool.updateOracle();
        assertEq(pool.price0Average(), 4e18);
    }

    function test_consultInvalidTokenReverts() public {
        vm.expectRevert("invalid token");
        pool.consult(IERC20(address(0x1234)), 1);
    }
}
