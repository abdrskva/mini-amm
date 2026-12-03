// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MiniAMM} from "../src/MiniAMM.sol";

/// @dev Plain test token with an open mint.
contract MockERC20 is ERC20 {
    constructor(string memory n, string memory s) ERC20(n, s) {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// @dev Token with a "callback" (like ERC-777 hooks): when the pool sends it out, it immediately calls
///      `pool.swap` again, trying to trade while the pool is in the middle of an operation.
contract CallbackToken is ERC20 {
    MiniAMM public pool;
    bool public armed;

    constructor() ERC20("Callback", "CB") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function arm(MiniAMM p) external {
        pool = p;
        armed = true;
    }

    function _update(address from, address to, uint256 value) internal override {
        super._update(from, to, value);
        if (armed && from == address(pool)) {
            armed = false; // one attempt is enough
            pool.swap(IERC20(address(this)), 1, 0, address(this)); // re-enter!
        }
    }
}
