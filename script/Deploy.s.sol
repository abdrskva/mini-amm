// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MiniAMM} from "../src/MiniAMM.sol";
import {MockERC20} from "../test/Mocks.sol";

/// @notice Deploys two open-mint test tokens + the pool on a testnet and seeds it with liquidity (price: 1 A = 4 B).
/// Usage: see README ("Deploy to Sepolia").
contract Deploy is Script {
    function run() external {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(pk);

        vm.startBroadcast(pk);
        MockERC20 a = new MockERC20("Mini Token A", "MTA");
        MockERC20 b = new MockERC20("Mini Token B", "MTB");
        MiniAMM pool = new MiniAMM(IERC20(address(a)), IERC20(address(b)));

        a.mint(deployer, 1_000_000e18);
        b.mint(deployer, 1_000_000e18);
        a.approve(address(pool), type(uint256).max);
        b.approve(address(pool), type(uint256).max);
        pool.addLiquidity(100_000e18, 400_000e18, 0);
        vm.stopBroadcast();

        console.log("Token A:", address(a));
        console.log("Token B:", address(b));
        console.log("MiniAMM:", address(pool));
    }
}
