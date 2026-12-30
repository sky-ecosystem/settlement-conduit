// SPDX-License-Identifier: AGPL-3.0-or-later
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";

import {SettlementConduit} from "../src/SettlementConduit.sol";
import {SettlementConduitMom} from "../src/SettlementConduitMom.sol";
import {VatMock} from "./mocks/VatMock.sol";
import {UsdsMock} from "./mocks/UsdsMock.sol";
import {UsdsJoinMock} from "./mocks/UsdsJoinMock.sol";
import {AllocatorVaultMock} from "./mocks/AllocatorVaultMock.sol";
import {AuthorityMock} from "./mocks/AuthorityMock.sol";

contract SettlementConduitTest is Test {
    uint256 constant WAD = 10 ** 18;
    uint256 constant RAY = 10 ** 27;
    bytes32 constant ILK = "ALLOCATOR-TEST-A";
    bytes32 constant REF = "settlement-1";
    uint256 constant CAP = 10_000_000 * WAD;
    uint256 constant TAU = 30 days;

    VatMock vat;
    UsdsMock usds;
    UsdsJoinMock usdsJoin;
    AllocatorVaultMock vault;
    SettlementConduit conduit;
    SettlementConduitMom mom;
    AuthorityMock chief;

    address buffer = makeAddr("buffer");
    address vow = makeAddr("vow");
    address subProxy = makeAddr("subProxy");
    address approver = makeAddr("approver");
    address executor = makeAddr("executor");
    address hat = makeAddr("hat");

    function setUp() public {
        vm.warp(1_790_000_000);

        // Core
        vat = new VatMock();
        usds = new UsdsMock();
        usdsJoin = new UsdsJoinMock(address(vat), address(usds));
        usds.rely(address(usdsJoin));

        // Counterparty allocation system: the buffer is a plain address that grants the allowance an AllocatorBuffer would
        vault = new AllocatorVaultMock(address(usdsJoin), ILK, buffer);
        vat.rely(address(vault));

        // Conduit and Mom
        conduit = new SettlementConduit(address(usdsJoin), vow);
        mom = new SettlementConduitMom(address(conduit));
        chief = new AuthorityMock();
        chief.lift(hat);
        mom.setAuthority(address(chief));
        conduit.rely(address(mom));

        // Permissions the conduit needs
        vat.rely(address(conduit)); // Outflows: Vat.suck
        vault.rely(address(conduit)); // Draw: AllocatorVault.draw
        vm.prank(buffer);
        usds.approve(address(conduit), type(uint256).max); // Draw and Pull: pull from the buffer

        // Configuration: a drawn route that is also paid
        conduit.file(ILK, "draw", address(vault));
        conduit.file(ILK, "send", subProxy);
        conduit.file(ILK, "capIn", CAP);
        conduit.file(ILK, "capOut", CAP);
        conduit.file("tau", TAU);
        conduit.hope(approver);
        conduit.mate(executor);
    }

    function _plot(SettlementConduit.Path path, uint256 wad, bytes32 ref, uint256 prior) internal returns (uint256) {
        vm.prank(approver);
        return conduit.plot(ILK, path, wad, ref, prior);
    }

    function _exec(uint256 id) internal {
        vm.prank(executor);
        conduit.exec(id);
    }

    function _expectCapExceeded(uint256 id) internal {
        vm.prank(executor);
        vm.expectRevert("SettlementConduit/cap-exceeded");
        conduit.exec(id);
    }

    /// @dev The instructions of `id` are gone from storage
    function _assertEmpty(uint256 id) internal view {
        (
            bytes32 ilk,
            SettlementConduit.Path path,
            address target,
            uint256 wad,
            uint256 eta,
            uint256 prior,
            bytes32 ref
        ) = conduit.settlements(id);
        assertEq(ilk, bytes32(0));
        assertEq(uint256(path), 0);
        assertEq(target, address(0));
        assertEq(wad, 0);
        assertEq(eta, 0);
        assertEq(prior, 0);
        assertEq(ref, bytes32(0));
    }

    /// @dev The counterparty funds its buffer through its own controller, under its own rate limits
    function _fundBuffer(uint256 wad) internal {
        vault.draw(wad);
    }

    // --- Constructor ---

    function testConstructor() public view {
        assertEq(address(conduit.vat()), address(vat));
        assertEq(address(conduit.usds()), address(usds));
        assertEq(address(conduit.usdsJoin()), address(usdsJoin));
        assertEq(conduit.vow(), vow);
        assertEq(conduit.wards(address(this)), 1);
        assertEq(vat.can(address(conduit), address(usdsJoin)), 1);
        assertEq(usds.allowance(address(conduit), address(usdsJoin)), type(uint256).max);
    }

    function testConstructorApproveFailed() public {
        // A token that does not confirm the UsdsJoin allowance would leave the conduit unable to join
        vm.mockCall(
            address(usds),
            abi.encodeWithSelector(UsdsMock.approve.selector, address(usdsJoin), type(uint256).max),
            abi.encode(false)
        );
        vm.expectRevert("SettlementConduit/approve-failed");
        new SettlementConduit(address(usdsJoin), vow);
    }

    // --- Administration ---

    function testAuth() public {
        address usr = makeAddr("usr");
        vm.startPrank(usr);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.rely(usr);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.deny(usr);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.hope(usr);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.nope(usr);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.mate(usr);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.hate(usr);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.file("delay", 1);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.file(ILK, "send", usr);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.file(ILK, "capIn", 1);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.close(ILK, SettlementConduit.Path.Draw, 1, REF);
        vm.stopPrank();
    }

    function testRoles() public {
        address usr = makeAddr("usr");
        conduit.rely(usr);
        assertEq(conduit.wards(usr), 1);
        conduit.deny(usr);
        assertEq(conduit.wards(usr), 0);
        conduit.hope(usr);
        assertEq(conduit.can(usr), 1);
        conduit.nope(usr);
        assertEq(conduit.can(usr), 0);
        conduit.mate(usr);
        assertEq(conduit.may(usr), 1);
        conduit.hate(usr);
        assertEq(conduit.may(usr), 0);
    }

    function testFile() public {
        conduit.file("stopped", 1);
        assertEq(conduit.stopped(), 1);
        conduit.file("delay", 1 days);
        assertEq(conduit.delay(), 1 days);
        conduit.file("tau", 7 days);
        assertEq(conduit.tau(), 7 days);
        vm.expectRevert("SettlementConduit/file-unrecognized-param");
        conduit.file("bad", 1);

        conduit.file(ILK, "capIn", 1);
        assertEq(conduit.cap(ILK, SettlementConduit.Dir.In), 1);
        conduit.file(ILK, "capOut", 2);
        assertEq(conduit.cap(ILK, SettlementConduit.Dir.Out), 2);
        vm.expectRevert("SettlementConduit/file-unrecognized-param");
        conduit.file(ILK, "bad", 1);

        // Each path is filed on its own and the others stand
        address usr = makeAddr("usr");
        conduit.file(ILK, "send", usr);
        assertEq(conduit.routes(ILK, SettlementConduit.Path.Draw), address(vault));
        assertEq(conduit.routes(ILK, SettlementConduit.Path.Pull), address(0));
        assertEq(conduit.routes(ILK, SettlementConduit.Path.Send), usr);
        conduit.file(ILK, "pull", buffer);
        assertEq(conduit.routes(ILK, SettlementConduit.Path.Draw), address(vault));
        assertEq(conduit.routes(ILK, SettlementConduit.Path.Pull), buffer);
        conduit.file(ILK, "draw", address(0));
        assertEq(conduit.routes(ILK, SettlementConduit.Path.Draw), address(0));
        assertEq(conduit.routes(ILK, SettlementConduit.Path.Pull), buffer);
        assertEq(conduit.routes(ILK, SettlementConduit.Path.Send), usr);
        conduit.file(ILK, "draw", address(vault));
        assertEq(conduit.routes(ILK, SettlementConduit.Path.Draw), address(vault));
        // A vault only serves the ilk it was deployed for
        vm.expectRevert("SettlementConduit/ilk-mismatch");
        conduit.file("OTHER-ILK", "draw", address(vault));
        vm.expectRevert("SettlementConduit/file-unrecognized-param");
        conduit.file(ILK, "bad", usr);
    }

    // --- Plotting ---

    function testPlot() public {
        conduit.file("delay", 1 days);
        vm.expectEmit(true, true, true, true);
        emit SettlementConduit.Plot(1, ILK, SettlementConduit.Path.Draw, 100 * WAD, block.timestamp + 1 days, 0, REF);
        uint256 id = _plot(SettlementConduit.Path.Draw, 100 * WAD, REF, 0);
        assertEq(id, 1);
        assertEq(conduit.ids(), 1);

        assertEq(uint256(conduit.status(id)), uint256(SettlementConduit.Status.Plotted));
        (
            bytes32 ilk,
            SettlementConduit.Path path,
            address target,
            uint256 wad,
            uint256 eta,
            uint256 prior,
            bytes32 ref
        ) = conduit.settlements(id);
        assertEq(ilk, ILK);
        assertEq(uint256(path), uint256(SettlementConduit.Path.Draw));
        assertEq(target, address(vault));
        assertEq(wad, 100 * WAD);
        assertEq(eta, block.timestamp + 1 days);
        assertEq(prior, 0);
        assertEq(ref, REF);
        assertEq(conduit.lookup(ILK, SettlementConduit.Dir.In, REF), id);
    }

    function testPlotReverts() public {
        vm.expectRevert("SettlementConduit/not-approver");
        conduit.plot(ILK, SettlementConduit.Path.Draw, 1, REF, 0);

        vm.startPrank(approver);
        vm.expectRevert("SettlementConduit/zero-wad");
        conduit.plot(ILK, SettlementConduit.Path.Draw, 0, REF, 0);
        // Only configured paths can be plotted
        vm.expectRevert("SettlementConduit/route-not-set");
        conduit.plot(ILK, SettlementConduit.Path.Pull, 1, REF, 0);
        vm.expectRevert("SettlementConduit/route-not-set");
        conduit.plot("OTHER-ILK", SettlementConduit.Path.Draw, 1, REF, 0);
        vm.expectRevert("SettlementConduit/route-not-set");
        conduit.plot("OTHER-ILK", SettlementConduit.Path.Send, 1, REF, 0);
        vm.expectRevert("SettlementConduit/invalid-prior");
        conduit.plot(ILK, SettlementConduit.Path.Draw, 1, REF, 99);
        conduit.plot(ILK, SettlementConduit.Path.Draw, 1, REF, 0);
        vm.expectRevert("SettlementConduit/ref-already-used");
        conduit.plot(ILK, SettlementConduit.Path.Draw, 1, REF, 0);
        // The same reference is fine for the other direction
        conduit.plot(ILK, SettlementConduit.Path.Send, 1, REF, 0);
        vm.stopPrank();

        // Both inflow paths share one reference namespace
        conduit.file(ILK, "pull", buffer);
        vm.prank(approver);
        vm.expectRevert("SettlementConduit/ref-already-used");
        conduit.plot(ILK, SettlementConduit.Path.Pull, 1, REF, 0);

        conduit.file("stopped", 1);
        vm.prank(approver);
        vm.expectRevert("SettlementConduit/stopped");
        conduit.plot(ILK, SettlementConduit.Path.Draw, 1, "other", 0);
    }

    // --- Dropping ---

    function testDrop() public {
        uint256 id = _plot(SettlementConduit.Path.Draw, 1, REF, 0);
        vm.prank(executor);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.drop(id);

        vm.expectEmit(true, true, true, true);
        emit SettlementConduit.Drop(id);
        vm.prank(approver);
        conduit.drop(id);
        assertEq(uint256(conduit.status(id)), uint256(SettlementConduit.Status.Dropped));
        _assertEmpty(id);
        assertEq(conduit.lookup(ILK, SettlementConduit.Dir.In, REF), 0);

        vm.prank(approver);
        vm.expectRevert("SettlementConduit/not-plotted");
        conduit.drop(id);
        vm.prank(executor);
        vm.expectRevert("SettlementConduit/not-plotted");
        conduit.exec(id);

        // The reference is free again, and wards can drop too, even while stopped
        uint256 id2 = _plot(SettlementConduit.Path.Draw, 1, REF, 0);
        conduit.file("stopped", 1);
        conduit.drop(id2);
        assertEq(uint256(conduit.status(id2)), uint256(SettlementConduit.Status.Dropped));
    }

    // --- Closure ---

    function testClose() public {
        uint256 inflow = _plot(SettlementConduit.Path.Draw, 1, REF, 0);
        uint256 payout = _plot(SettlementConduit.Path.Send, 1, REF, inflow);

        // Wards only: approvers drop, they do not record external settlements
        vm.prank(approver);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.close(ILK, SettlementConduit.Path.Draw, 1, REF);
        vm.expectRevert("SettlementConduit/zero-wad");
        conduit.close(ILK, SettlementConduit.Path.Draw, 0, REF);
        vm.prank(executor);
        vm.expectRevert("SettlementConduit/prior-not-settled");
        conduit.exec(payout);

        // An executive settled the inflow directly, so governance closes the obligation by its key
        vm.expectEmit(true, true, true, true);
        emit SettlementConduit.Close(inflow, ILK, SettlementConduit.Path.Draw, 1, REF);
        uint256 closed = conduit.close(ILK, SettlementConduit.Path.Draw, 1, REF);
        assertEq(closed, inflow);
        assertEq(conduit.ids(), 2); // the plotted leg held the reference, so no new id is used
        assertEq(uint256(conduit.status(inflow)), uint256(SettlementConduit.Status.Closed));
        _assertEmpty(inflow);
        // The reference stays consumed and the leg is final
        assertEq(conduit.lookup(ILK, SettlementConduit.Dir.In, REF), inflow);
        vm.prank(approver);
        vm.expectRevert("SettlementConduit/ref-already-used");
        conduit.plot(ILK, SettlementConduit.Path.Draw, 1, REF, 0);
        vm.expectRevert("SettlementConduit/not-plotted");
        conduit.close(ILK, SettlementConduit.Path.Draw, 1, REF);
        vm.prank(approver);
        vm.expectRevert("SettlementConduit/not-plotted");
        conduit.drop(inflow);
        vm.prank(executor);
        vm.expectRevert("SettlementConduit/not-plotted");
        conduit.exec(inflow);
        // Nothing moved
        assertEq(vault.drawn(), 0);
        assertEq(vat.dai(vow), 0);
        // A closed leg satisfies the dependency of the legs that wait for it, now and at plotting
        _exec(payout);
        _plot(SettlementConduit.Path.Send, 1, "later", inflow);

        // An executed leg cannot be closed: that obligation settled through the conduit
        vm.expectRevert("SettlementConduit/not-plotted");
        conduit.close(ILK, SettlementConduit.Path.Send, 1, REF);

        // Closing stays available while stopped, like dropping
        uint256 other = _plot(SettlementConduit.Path.Draw, 1, "other", 0);
        conduit.file("stopped", 1);
        conduit.close(ILK, SettlementConduit.Path.Draw, 1, "other");
        assertEq(uint256(conduit.status(other)), uint256(SettlementConduit.Status.Closed));
    }

    function testCloseAfterDrop() public {
        // An approver drops the leg an executive already paid, before the executive's close lands
        uint256 wad = 400_000 * WAD;
        uint256 inflow = _plot(SettlementConduit.Path.Draw, wad, REF, 0);
        uint256 payout = _plot(SettlementConduit.Path.Send, 1, REF, inflow);
        vm.prank(approver);
        conduit.drop(inflow);
        assertEq(conduit.lookup(ILK, SettlementConduit.Dir.In, REF), 0);

        // The close names the obligation, so it consumes the reference again under a new id. Only the status and
        // the reference are stored; the event is the record of the settlement.
        vm.expectEmit(true, true, true, true);
        emit SettlementConduit.Close(3, ILK, SettlementConduit.Path.Draw, wad, REF);
        uint256 closed = conduit.close(ILK, SettlementConduit.Path.Draw, wad, REF);
        assertEq(closed, 3);
        assertEq(conduit.ids(), 3);
        assertEq(uint256(conduit.status(closed)), uint256(SettlementConduit.Status.Closed));
        _assertEmpty(closed);
        assertEq(conduit.lookup(ILK, SettlementConduit.Dir.In, REF), closed);
        // The obligation cannot be plotted a second time, on either inflow path
        conduit.file(ILK, "pull", buffer);
        vm.prank(approver);
        vm.expectRevert("SettlementConduit/ref-already-used");
        conduit.plot(ILK, SettlementConduit.Path.Pull, wad, REF, 0);
        // The payout that named the dropped leg stays blocked; one that names the closed leg executes
        vm.prank(executor);
        vm.expectRevert("SettlementConduit/prior-not-settled");
        conduit.exec(payout);
        _exec(_plot(SettlementConduit.Path.Send, 1, "later", closed));
    }

    function testCloseReplotted() public {
        // The approver drops and plots the same reference again, with a corrected amount, before the executive casts
        uint256 wad = 400_000 * WAD;
        uint256 first = _plot(SettlementConduit.Path.Send, wad, REF, 0);
        vm.prank(approver);
        conduit.drop(first);
        uint256 second = _plot(SettlementConduit.Path.Send, wad + 1, REF, 0);

        // The close reaches the leg that now holds the reference, so nothing pays a second time. The event describes
        // the settlement as the executive made it; the leg's own instructions are in its Plot event.
        vm.expectEmit(true, true, true, true);
        emit SettlementConduit.Close(second, ILK, SettlementConduit.Path.Send, wad, REF);
        uint256 closed = conduit.close(ILK, SettlementConduit.Path.Send, wad, REF);
        assertEq(closed, second);
        assertEq(uint256(conduit.status(second)), uint256(SettlementConduit.Status.Closed));
        _assertEmpty(second);
        vm.prank(executor);
        vm.expectRevert("SettlementConduit/not-plotted");
        conduit.exec(second);
        assertEq(usds.balanceOf(subProxy), 0);
    }

    function testCloseUnplotted() public {
        // An executive paid an obligation that nobody plotted: a new id is closed at once, with no instructions
        uint256 closed = conduit.close(ILK, SettlementConduit.Path.Send, 1, REF);
        assertEq(closed, 1);
        assertEq(conduit.ids(), 1);
        assertEq(uint256(conduit.status(closed)), uint256(SettlementConduit.Status.Closed));
        _assertEmpty(closed);
        assertEq(conduit.lookup(ILK, SettlementConduit.Dir.Out, REF), closed);
        // The reference is consumed for its direction only
        _plot(SettlementConduit.Path.Draw, 1, REF, 0);
        vm.prank(approver);
        vm.expectRevert("SettlementConduit/ref-already-used");
        conduit.plot(ILK, SettlementConduit.Path.Send, 1, REF, 0);
        // A disabled path can still be closed: nothing about the path is stored
        conduit.file(ILK, "send", address(0));
        uint256 again = conduit.close(ILK, SettlementConduit.Path.Send, 1, "other");
        assertEq(uint256(conduit.status(again)), uint256(SettlementConduit.Status.Closed));
        assertEq(conduit.lookup(ILK, SettlementConduit.Dir.Out, "other"), again);
    }

    // --- Execution ---

    function testExecDraw() public {
        uint256 wad = 1_000_000 * WAD;
        uint256 id = _plot(SettlementConduit.Path.Draw, wad, REF, 0);
        uint256 supplyBefore = usds.totalSupply();

        vm.expectEmit(true, true, true, true);
        emit SettlementConduit.Exec(id, ILK, SettlementConduit.Path.Draw, wad, vow);
        _exec(id);

        assertEq(vault.drawn(), wad); // counterparty debt increased
        assertEq(vat.dai(vow), wad * RAY); // Core surplus credited
        assertEq(usds.balanceOf(buffer), 0); // USDS only passed through the buffer
        assertEq(usds.balanceOf(address(conduit)), 0); // and through the conduit
        assertEq(vat.dai(address(conduit)), 0);
        assertEq(usds.totalSupply(), supplyBefore); // minted and burned within the leg
        assertEq(uint256(conduit.status(id)), uint256(SettlementConduit.Status.Executed));
        _assertEmpty(id); // only the status and the reference remain
        (uint256 spentWad, uint256 spentLast) = conduit.spent(ILK, SettlementConduit.Dir.In);
        assertEq(spentWad, wad);
        assertEq(spentLast, block.timestamp);

        // Replay
        vm.prank(executor);
        vm.expectRevert("SettlementConduit/not-plotted");
        conduit.exec(id);
    }

    function testExecPull() public {
        // The same counterparty also has a pre-funded path: it moves USDS into its buffer itself and nothing is drawn
        conduit.file(ILK, "pull", buffer);
        uint256 wad = 1_000_000 * WAD;
        uint256 id = _plot(SettlementConduit.Path.Pull, wad, REF, 0);

        // Until the counterparty funds the buffer the leg cannot execute and stays plotted
        vm.prank(executor);
        vm.expectRevert("Usds/insufficient-balance");
        conduit.exec(id);
        assertEq(uint256(conduit.status(id)), uint256(SettlementConduit.Status.Plotted));

        _fundBuffer(wad);
        uint256 supplyBefore = usds.totalSupply();
        vm.expectEmit(true, true, true, true);
        emit SettlementConduit.Exec(id, ILK, SettlementConduit.Path.Pull, wad, vow);
        _exec(id);

        assertEq(usds.balanceOf(buffer), 0);
        assertEq(vat.dai(vow), wad * RAY); // Core surplus credited
        assertEq(usds.totalSupply(), supplyBefore - wad); // burned on join
        assertEq(vault.drawn(), wad); // the counterparty's own funding draw; the conduit drew nothing
        assertEq(uint256(conduit.status(id)), uint256(SettlementConduit.Status.Executed));
        (uint256 spentWad,) = conduit.spent(ILK, SettlementConduit.Dir.In);
        assertEq(spentWad, wad);
    }

    function testExecSend() public {
        uint256 wad = 500_000 * WAD;
        uint256 id = _plot(SettlementConduit.Path.Send, wad, REF, 0);

        vm.expectEmit(true, true, true, true);
        emit SettlementConduit.Exec(id, ILK, SettlementConduit.Path.Send, wad, subProxy);
        _exec(id);

        assertEq(usds.balanceOf(subProxy), wad); // counterparty paid
        assertEq(vat.sin(vow), wad * RAY); // booked as Vow sin
        assertEq(vat.dai(vow), 0); // Vow gross dai unchanged
        assertEq(vat.dai(address(conduit)), 0); // the conduit keeps nothing
        assertEq(vat.vice(), wad * RAY);
        assertEq(vat.debt(), wad * RAY);
        assertEq(uint256(conduit.status(id)), uint256(SettlementConduit.Status.Executed));
        (uint256 spentWad, uint256 spentLast) = conduit.spent(ILK, SettlementConduit.Dir.Out);
        assertEq(spentWad, wad);
        assertEq(spentLast, block.timestamp);
    }

    function testExecSendRecipientOnly() public {
        // A SubProxy without an allocator vault, such as SkyBase or Keel, can be paid but never drawn from
        bytes32 key = "SKYBASE";
        address skybase = makeAddr("skybase");
        conduit.file(key, "send", skybase);
        conduit.file(key, "capOut", CAP);
        vm.prank(approver);
        vm.expectRevert("SettlementConduit/route-not-set");
        conduit.plot(key, SettlementConduit.Path.Draw, 1, REF, 0);
        vm.prank(approver);
        vm.expectRevert("SettlementConduit/route-not-set");
        conduit.plot(key, SettlementConduit.Path.Pull, 1, REF, 0);

        // An outflow stands alone: there is no inflow to depend on
        uint256 wad = 200_000 * WAD;
        vm.prank(approver);
        uint256 id = conduit.plot(key, SettlementConduit.Path.Send, wad, REF, 0);
        _exec(id);
        assertEq(usds.balanceOf(skybase), wad);
        assertEq(vat.sin(vow), wad * RAY);
        assertEq(uint256(conduit.status(id)), uint256(SettlementConduit.Status.Executed));
    }

    function testExecReverts() public {
        uint256 id = _plot(SettlementConduit.Path.Send, 1, REF, 0);

        vm.expectRevert("SettlementConduit/not-executor");
        conduit.exec(id);

        vm.prank(executor);
        vm.expectRevert("SettlementConduit/not-plotted");
        conduit.exec(99);

        conduit.file("stopped", 1);
        vm.prank(executor);
        vm.expectRevert("SettlementConduit/stopped");
        conduit.exec(id);
        conduit.file("stopped", 0);

        vat.cage();
        vm.prank(executor);
        vm.expectRevert("SettlementConduit/vat-not-live");
        conduit.exec(id);
    }

    function testExecTransferFailed() public {
        uint256 wad = 100 * WAD;
        uint256 id = _plot(SettlementConduit.Path.Draw, wad, REF, 0);

        // A pull the token does not confirm reverts the whole leg, draw included, and the leg stays plotted
        vm.mockCall(
            address(usds),
            abi.encodeWithSelector(UsdsMock.transferFrom.selector, buffer, address(conduit), wad),
            abi.encode(false)
        );
        vm.prank(executor);
        vm.expectRevert("SettlementConduit/transfer-failed");
        conduit.exec(id);
        vm.clearMockedCalls();
        assertEq(vault.drawn(), 0);
        assertEq(usds.balanceOf(buffer), 0);
        assertEq(uint256(conduit.status(id)), uint256(SettlementConduit.Status.Plotted));

        // Once the token behaves the leg executes
        _exec(id);
        assertEq(uint256(conduit.status(id)), uint256(SettlementConduit.Status.Executed));
    }

    function testExecDelay() public {
        conduit.file("delay", 1 days);
        uint256 id = _plot(SettlementConduit.Path.Send, 1, REF, 0);
        vm.prank(executor);
        vm.expectRevert("SettlementConduit/premature");
        conduit.exec(id);
        vm.warp(block.timestamp + 1 days);
        _exec(id);
    }

    function testExecPrior() public {
        uint256 inflow = _plot(SettlementConduit.Path.Draw, 1, REF, 0);
        uint256 payout = _plot(SettlementConduit.Path.Send, 1, REF, inflow);
        vm.prank(executor);
        vm.expectRevert("SettlementConduit/prior-not-settled");
        conduit.exec(payout);
        _exec(inflow);
        _exec(payout);
    }

    function testExecPriorDropped() public {
        // A dependent leg whose prior was dropped is stuck until it is dropped and plotted again with the
        // replacement as prior; its reference is free again after the drop
        uint256 inflow = _plot(SettlementConduit.Path.Draw, 1, REF, 0);
        uint256 payout = _plot(SettlementConduit.Path.Send, 1, REF, inflow);
        vm.prank(approver);
        conduit.drop(inflow);
        uint256 replacement = _plot(SettlementConduit.Path.Draw, 1, REF, 0);
        _exec(replacement);
        vm.prank(executor);
        vm.expectRevert("SettlementConduit/prior-not-settled");
        conduit.exec(payout);
        vm.prank(approver);
        conduit.drop(payout);
        uint256 payout2 = _plot(SettlementConduit.Path.Send, 1, REF, replacement);
        _exec(payout2);
    }

    function testExecRouteChanged() public {
        uint256 payout = _plot(SettlementConduit.Path.Send, 1, REF, 0);
        uint256 inflow = _plot(SettlementConduit.Path.Draw, 1, REF, 0);

        // Changing the path of a leg makes it non-executable
        conduit.file(ILK, "send", makeAddr("newSubProxy"));
        vm.prank(executor);
        vm.expectRevert("SettlementConduit/route-changed");
        conduit.exec(payout);
        // Other paths of the ilk are not affected
        conduit.file(ILK, "pull", buffer);
        _exec(inflow);
        // Restoring the path makes the leg executable again
        conduit.file(ILK, "send", subProxy);
        _exec(payout);

        // Disabling a path counts as a change too
        uint256 inflow2 = _plot(SettlementConduit.Path.Draw, 1, "other", 0);
        conduit.file(ILK, "draw", address(0));
        vm.prank(executor);
        vm.expectRevert("SettlementConduit/route-changed");
        conduit.exec(inflow2);
    }

    function testExecCap() public {
        uint256 a = _plot(SettlementConduit.Path.Send, CAP, "a", 0);
        uint256 b = _plot(SettlementConduit.Path.Send, 1, "b", 0);
        _exec(a);
        // Splitting cannot bypass the aggregate cap within the period
        _expectCapExceeded(b);
        // The other leg has its own cap
        uint256 c = _plot(SettlementConduit.Path.Draw, CAP, "c", 0);
        _exec(c);
        // Next period
        vm.warp((block.timestamp / TAU + 1) * TAU);
        _exec(b);
    }

    function testExecCapSharedAcrossPaths() public {
        // Both inflow paths count against the one inflow cap
        conduit.file(ILK, "pull", buffer);
        uint256 a = _plot(SettlementConduit.Path.Draw, CAP, "a", 0);
        uint256 b = _plot(SettlementConduit.Path.Pull, 1, "b", 0);
        _fundBuffer(1);
        _exec(a);
        _expectCapExceeded(b);
        (uint256 spentWad,) = conduit.spent(ILK, SettlementConduit.Dir.In);
        assertEq(spentWad, CAP);
        vm.warp((block.timestamp / TAU + 1) * TAU);
        _exec(b);
    }

    function testExecCapNoTau() public {
        conduit.file("tau", 0);
        uint256 a = _plot(SettlementConduit.Path.Send, CAP, "a", 0);
        uint256 b = _plot(SettlementConduit.Path.Send, 1, "b", 0);
        _exec(a);
        vm.warp(block.timestamp + 365 days);
        _expectCapExceeded(b);
        // Moving to periodic caps: the lifetime total belongs to an earlier period, so the counter restarts
        conduit.file("tau", TAU);
        _exec(b);
    }

    function testExecCapTauChangeKeepsSpent() public {
        uint256 a = _plot(SettlementConduit.Path.Send, CAP, "a", 0);
        uint256 b = _plot(SettlementConduit.Path.Send, 1, "b", 0);
        _exec(a);

        // Filing a new tau does not grant a fresh cap by itself
        conduit.file("tau", TAU * 2);
        _expectCapExceeded(b);
        conduit.file("tau", TAU / 2);
        _expectCapExceeded(b);
        conduit.file("tau", 0);
        _expectCapExceeded(b);

        // A longer tau extends the running period past the old boundary
        conduit.file("tau", TAU * 2);
        vm.warp((block.timestamp / TAU + 1) * TAU);
        _expectCapExceeded(b);
        // until its own boundary
        vm.warp((block.timestamp / (TAU * 2) + 1) * (TAU * 2));
        _exec(b);
    }

    function testExecCapTauShortened() public {
        uint256 a = _plot(SettlementConduit.Path.Send, CAP, "a", 0);
        uint256 b = _plot(SettlementConduit.Path.Send, 1, "b", 0);
        _exec(a);
        uint256 last = block.timestamp;

        // Same period under the shorter tau: the counter stands
        conduit.file("tau", 7 days);
        vm.warp((last / 7 days + 1) * 7 days - 1);
        _expectCapExceeded(b);
        // Next period under the shorter tau: the counter restarts, as the new length means
        vm.warp(block.timestamp + 1);
        _exec(b);
    }

    function testExecCapTauLengthenedCountsRunningPeriod() public {
        // Documented effect: a longer tau counts only the running period's spend. Two full periods execute
        // under the old tau; after doubling tau and raising the cap, the doubled period admits
        // the new cap less the running period's spend, not less both periods' spend.
        uint256 start = (block.timestamp / (TAU * 2)) * (TAU * 2);
        vm.warp(start + 1);
        _exec(_plot(SettlementConduit.Path.Send, CAP, "a", 0));
        vm.warp(start + TAU + 1);
        _exec(_plot(SettlementConduit.Path.Send, CAP, "b", 0));

        conduit.file("tau", TAU * 2);
        conduit.file(ILK, "capOut", CAP * 5 / 2);
        uint256 over = _plot(SettlementConduit.Path.Send, CAP * 3 / 2 + 1, "over", 0);
        _expectCapExceeded(over);
        _exec(_plot(SettlementConduit.Path.Send, CAP * 3 / 2, "c", 0));
        (uint256 spentWad,) = conduit.spent(ILK, SettlementConduit.Dir.Out);
        assertEq(spentWad, CAP * 5 / 2); // while the doubled period actually saw 3.5 caps
    }

    function testExecCapTauNonMultipleMovesReset() public {
        // Documented effect: a new tau that is not a multiple of the old one can bring the next restart forward
        uint256 start = (block.timestamp / 90 days) * 90 days;
        vm.warp(start + 40 days); // 30-day period [30, 60) and 45-day period [0, 45)
        _exec(_plot(SettlementConduit.Path.Send, CAP, "a", 0));
        uint256 b = _plot(SettlementConduit.Path.Send, 1, "b", 0);

        vm.warp(start + 46 days); // still in the 30-day period, past the 45-day boundary
        _expectCapExceeded(b);
        conduit.file("tau", 45 days);
        _exec(b);
    }

    // --- Mom ---

    function testMomStop() public {
        uint256 id = _plot(SettlementConduit.Path.Send, 1, REF, 0);

        vm.prank(makeAddr("nobody"));
        vm.expectRevert("SettlementConduitMom/not-authorized");
        mom.stop();

        vm.prank(hat);
        mom.stop();
        assertEq(conduit.stopped(), 1);
        vm.prank(executor);
        vm.expectRevert("SettlementConduit/stopped");
        conduit.exec(id);

        // Restarting is a regular governance action
        conduit.file("stopped", 0);
        _exec(id);

        // The owner can stop as well
        mom.stop();
        assertEq(conduit.stopped(), 1);
    }

    function testMomStopWithoutAuthority() public {
        // Without an authority nobody but the owner can stop, not even the hat
        mom.setAuthority(address(0));
        vm.prank(hat);
        vm.expectRevert("SettlementConduitMom/not-authorized");
        mom.stop();
        assertEq(conduit.stopped(), 0);

        // The Mom itself is always authorized, as in the other Mom contracts
        vm.prank(address(mom));
        mom.stop();
        assertEq(conduit.stopped(), 1);
    }

    function testMomAdmin() public {
        address usr = makeAddr("usr");
        vm.prank(usr);
        vm.expectRevert("SettlementConduitMom/only-owner");
        mom.setOwner(usr);
        vm.prank(usr);
        vm.expectRevert("SettlementConduitMom/only-owner");
        mom.setAuthority(usr);
        mom.setAuthority(usr);
        assertEq(mom.authority(), usr);
        mom.setOwner(usr);
        assertEq(mom.owner(), usr);
    }
}
