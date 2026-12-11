// SPDX-License-Identifier: GPL-3.0-or-later

pragma solidity ^0.8.24;

import { IERC4626 } from "@openzeppelin/contracts/interfaces/IERC4626.sol";

import { ERC4626WrapperBaseTest, ERC4626SetupState, ForkState } from "../ERC4626WrapperBase.t.sol";

contract ERC4626MonadEulerWNVDAxTest is ERC4626WrapperBaseTest {
    function _setupFork() internal pure override returns (ForkState memory forkState) {
        // Notice that when executing this function, the fork has not yet been created, so all chain states are empty.
        forkState.network = "monad";
        forkState.blockNumber = 126890000;
    }

    function _setUpForkTestVariables() internal pure override returns (ERC4626SetupState memory erc4626State) {
        // EVK Vault ewNVDAx-1
        erc4626State.wrapper = IERC4626(0x7e4408Ef7091260882483EE104A164b8f05AA594);
        // Donor of wNVDAx tokens
        erc4626State.underlyingDonor = 0x188d586Ddcf52439676Ca21A244753fA19F9Ea8e;
        erc4626State.amountToDonate = 1e3 * 1e18;
    }
}
