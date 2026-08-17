// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Currency} from "v4-core/src/types/Currency.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {IERC20Minimal} from "v4-core/src/interfaces/external/IERC20Minimal.sol";

/// @notice Minimal settle/take helpers.
/// @dev PRD §6.6: every asserted hook delta is paired with an explicit `take()`/`settle()`, and
///      positive deltas must be resolved inside the unlock cycle or `unlockCallback` reverts with
///      `CurrencyNotSettled`. These two functions are the only places the hook touches the
///      manager's balance accounting, which keeps that pairing auditable.
library CurrencySettler {
    error NativeCurrencyNotSupported();

    /// @notice Pay `amount` of `currency` to the manager from `payer`.
    /// @dev `sync` must immediately precede the transfer, with no intervening `sync` of any
    ///      currency — the manager reads its own balance delta on `settle`.
    function settleTo(Currency currency, IPoolManager manager, address payer, uint256 amount) internal {
        if (amount == 0) return;
        if (currency.isAddressZero()) revert NativeCurrencyNotSupported();
        manager.sync(currency);
        if (payer == address(this)) {
            IERC20Minimal(Currency.unwrap(currency)).transfer(address(manager), amount);
        } else {
            IERC20Minimal(Currency.unwrap(currency)).transferFrom(payer, address(manager), amount);
        }
        manager.settle();
    }

    /// @notice Withdraw `amount` of `currency` from the manager to `recipient`.
    function takeTo(Currency currency, IPoolManager manager, address recipient, uint256 amount) internal {
        if (amount == 0) return;
        manager.take(currency, recipient, amount);
    }
}
