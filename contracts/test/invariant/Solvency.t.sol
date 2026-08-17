// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {console2} from "forge-std/console2.sol";
import {LandfallTestBase} from "../utils/LandfallTestBase.sol";
import {InvariantHandler} from "./InvariantHandler.sol";
import {Arrival, Status} from "../../src/interfaces/ILandfall.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {StateLibrary} from "v4-core/src/libraries/StateLibrary.sol";
import {Currency} from "v4-core/src/types/Currency.sol";

/// @notice PRD section 8.4. Run the full 10 000-run gate with `FOUNDRY_PROFILE=deep`.
contract SolvencyInvariantTest is LandfallTestBase {
    using StateLibrary for IPoolManager;

    InvariantHandler internal h;

    function setUp() public {
        _deployProtocol();
        warmOracle();

        h = new InvariantHandler(hook, reserve, handler, spoke, swapRouter, protectedKey, RELAYER);
        reserve.setOwner(address(h));

        targetContract(address(h));

        bytes4[] memory selectors = new bytes4[](8);
        selectors[0] = InvariantHandler.register.selector;
        selectors[1] = InvariantHandler.land.selector;
        selectors[2] = InvariantHandler.expire.selector;
        selectors[3] = InvariantHandler.swap.selector;
        selectors[4] = InvariantHandler.sandwich.selector;
        selectors[5] = InvariantHandler.seedReserve.selector;
        selectors[6] = InvariantHandler.withdrawReserve.selector;
        selectors[7] = InvariantHandler.warp.selector;
        targetSelector(FuzzSelector({addr: address(h), selectors: selectors}));
    }

    // =======================================================================================

    /// @notice PRD section 5.5, the headline invariant.
    /// @dev Written as the weighted sum the PRD specifies. `exposure` is that product
    ///      (locked output x bandBps / 10 000) computed per arrival at registration and stored,
    ///      denominated in the OUTPUT currency so both sides of the comparison are in the same
    ///      units. See DECISIONS.md D-008.
    function invariant_solvency() public view {
        (uint256 committed0, uint256 held0) = hook.solvency(c0);
        (uint256 committed1, uint256 held1) = hook.solvency(c1);
        assertLe(committed0, held0, "solvency violated on currency0");
        assertLe(committed1, held1, "solvency violated on currency1");

        // and the committed figure really is the sum over active arrivals
        uint256 sum0;
        uint256 sum1;
        uint256 n = h.relayHashCount();
        for (uint256 i; i < n; ++i) {
            Arrival memory a = hook.getArrival(h.relayHashAt(i));
            if (a.status != Status.Registered) continue;
            if (a.zeroForOne) sum1 += a.exposure;
            else sum0 += a.exposure;
        }
        assertEq(sum0, committed0, "committed exposure drifted from the weighted sum, currency0");
        assertEq(sum1, committed1, "committed exposure drifted from the weighted sum, currency1");
    }

    /// @notice No Landed -> Registered. The status machine is one-way.
    function invariant_noResurrection() public view {
        uint256 n = h.relayHashCount();
        for (uint256 i; i < n; ++i) {
            bytes32 hash_ = h.relayHashAt(i);
            uint8 high = h.highWaterStatus(hash_);
            uint8 now_ = uint8(hook.getArrival(hash_).status);
            if (high >= uint8(Status.Landed)) {
                assertGe(now_, high, "an arrival went backwards through the status machine");
            }
        }
    }

    /// @notice The reserve's claims are always fully backed by real tokens in the manager.
    /// @dev ERC-6909 balances are unsigned, so "non-negative" is only interesting as
    ///      "not fictitious": every claim must be redeemable.
    function invariant_reserveNonNegative() public view {
        uint256 claims0 = reserve.inventory(c0);
        uint256 claims1 = reserve.inventory(c1);
        assertLe(claims0, usdc.balanceOf(address(manager)), "currency0 claims exceed the manager's holdings");
        assertLe(claims1, weth.balanceOf(address(manager)), "currency1 claims exceed the manager's holdings");
    }

    /// @notice Premium and forfeited bonds only ever accumulate; nothing leaks to an arbitrary
    ///         address. PRD section 8.4.
    function invariant_capitalMonotonic() public view {
        assertFalse(h.capitalWentBackwards(), "retained premium or forfeited bonds decreased");
    }

    /// @notice PRD section 5.4 - theta < bandBps for every arrival, at every step.
    function invariant_thetaBelowBand() public view {
        uint256 n = h.relayHashCount();
        for (uint256 i; i < n; ++i) {
            Arrival memory a = hook.getArrival(h.relayHashAt(i));
            if (a.status == Status.None) continue;
            assertLt(a.thetaBps, a.bandBps, "theta reached or passed the band");
        }
    }

    /// @notice Landfall can under-protect; it cannot brick the pool (PRD section 15.3).
    /// @dev If the pool still has liquidity, an ordinary swap must still go through.
    function invariant_poolStillSwappable() public {
        if (IPoolManager(address(manager)).getLiquidity(protectedId) == 0) return;
        uint256 before = weth.balanceOf(address(this));
        swapUsdcForWeth(protectedKey, 1_000e6);
        assertGt(weth.balanceOf(address(this)), before, "the pool stopped accepting ordinary swaps");
    }

    function invariant_callSummary() public view {
        console2.log("registered / landed / expired", h.registered(), h.landed(), h.expired());
        console2.log("swaps / sandwiches           ", h.swaps(), h.sandwiches());
    }
}
