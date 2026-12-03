// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MiniAMM} from "../src/MiniAMM.sol";
import {MockERC20} from "./Mocks.sol";

/// @dev The formula exactly as written in Uniswap V2's UniswapV2Library.getAmountOut.
function uniswapV2GetAmountOut(uint256 amountIn, uint256 reserveIn, uint256 reserveOut) pure returns (uint256) {
    require(amountIn > 0, "UniswapV2Library: INSUFFICIENT_INPUT_AMOUNT");
    require(reserveIn > 0 && reserveOut > 0, "UniswapV2Library: INSUFFICIENT_LIQUIDITY");
    uint256 amountInWithFee = amountIn * 997;
    uint256 numerator = amountInWithFee * reserveOut;
    uint256 denominator = reserveIn * 1000 + amountInWithFee;
    return numerator / denominator;
}

/// @notice Offline parity: our getAmountOut equals the Uniswap V2 formula for ANY inputs.
contract UniswapParityTest is Test {
    MiniAMM pool;

    function setUp() public {
        pool = new MiniAMM(IERC20(address(new MockERC20("A", "A"))), IERC20(address(new MockERC20("B", "B"))));
    }

    function testFuzz_sameAsUniswapV2Formula(uint96 x, uint96 rin, uint96 rout) public view {
        x = uint96(bound(x, 1, type(uint96).max));
        rin = uint96(bound(rin, 1, type(uint96).max));
        rout = uint96(bound(rout, 1, type(uint96).max));
        assertEq(pool.getAmountOut(x, rin, rout), uniswapV2GetAmountOut(x, rin, rout));
    }

    function test_knownVectors() public view {
        assertEq(pool.getAmountOut(100, 1000, 1000), uniswapV2GetAmountOut(100, 1000, 1000));
        assertEq(pool.getAmountOut(100_000, 1_000_000, 4_000_000), 362_644);
    }
}

interface IUniswapV2Pair {
    function getReserves() external view returns (uint112 r0, uint112 r1, uint32 ts);
}

interface IUniswapV2Router {
    function getAmountOut(uint256 amountIn, uint256 reserveIn, uint256 reserveOut) external pure returns (uint256);
}

/// @notice Online parity: compare with the REAL Uniswap V2 router and the REAL WETH/USDC pair on Ethereum mainnet.
///         Needs an RPC URL:  export MAINNET_RPC_URL=https://eth-mainnet.g.alchemy.com/v2/<key>
///         Without it the test is skipped.
contract UniswapForkParityTest is Test {
    address constant PAIR_WETH_USDC = 0xB4e16d0168e52d35CaCD2c6185b44281Ec28C9Dc;
    address constant ROUTER_V2 = 0x7a250d5630B4cF539739dF2C5dAcb4c659F2488D;

    function test_matchesRealUniswapV2() public {
        string memory rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        if (bytes(rpc).length == 0) vm.skip(true);
        vm.createSelectFork(rpc);

        MiniAMM pool = new MiniAMM(IERC20(address(new MockERC20("A", "A"))), IERC20(address(new MockERC20("B", "B"))));
        (uint112 r0, uint112 r1,) = IUniswapV2Pair(PAIR_WETH_USDC).getReserves();

        uint256[5] memory amounts = [uint256(1), 1e6, 1e12, 1e18, uint256(r0) / 10];
        for (uint256 i = 0; i < amounts.length; i++) {
            uint256 real0 = IUniswapV2Router(ROUTER_V2).getAmountOut(amounts[i], r0, r1);
            uint256 real1 = IUniswapV2Router(ROUTER_V2).getAmountOut(amounts[i], r1, r0);
            assertEq(pool.getAmountOut(amounts[i], r0, r1), real0);
            assertEq(pool.getAmountOut(amounts[i], r1, r0), real1);
        }
    }
}
