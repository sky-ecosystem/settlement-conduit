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
    bytes32 constant ILK = "ALLOCATOR-PRIME-A";
    bytes32 constant REF = "settlement-1";
    uint256 constant CAP = 10_000_000 * WAD;
    uint256 constant WINDOW = 30 days;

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
    address operator = makeAddr("operator");
    address hat = makeAddr("hat");

    function setUp() public {
        vm.warp(1_790_000_000);

        // Core
        vat = new VatMock();
        usds = new UsdsMock();
        usdsJoin = new UsdsJoinMock(address(vat), address(usds));
        usds.rely(address(usdsJoin));

        // Prime allocation system: the buffer is a plain address that grants the allowance an AllocatorBuffer would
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
        vat.rely(address(conduit)); // Core-to-Prime: Vat.suck
        vault.rely(address(conduit)); // Prime-to-Core: AllocatorVault.draw
        vm.prank(buffer);
        usds.approve(address(conduit), type(uint256).max); // Prime-to-Core: pull from the buffer

        // Configuration: a drawn route that is also paid
        conduit.file(ILK, "draw", address(vault));
        conduit.file(ILK, "send", subProxy);
        conduit.file(ILK, "capPrimeToCore", CAP);
        conduit.file(ILK, "capCoreToPrime", CAP);
        conduit.file("window", WINDOW);
        conduit.addApprover(approver);
        conduit.addOperator(operator);
    }

    function _approve(SettlementConduit.Path path, uint256 wad, bytes32 ref, uint256 prior) internal returns (uint256) {
        vm.prank(approver);
        return conduit.approve(ILK, path, wad, ref, prior);
    }

    function _exec(uint256 id) internal {
        vm.prank(operator);
        conduit.exec(id);
    }

    function _expectCapExceeded(uint256 id) internal {
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/cap-exceeded");
        conduit.exec(id);
    }

    function _status(uint256 id) internal view returns (SettlementConduit.Status status) {
        (,, status,,,,,) = conduit.settlements(id);
    }

    /// @dev The Prime funds its buffer through its own controller, under its own rate limits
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
        conduit.addApprover(usr);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.removeApprover(usr);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.addOperator(usr);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.removeOperator(usr);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.file("delay", 1);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.file(ILK, "send", usr);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.file(ILK, "capPrimeToCore", 1);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.close(1);
        vm.stopPrank();
    }

    function testRoles() public {
        address usr = makeAddr("usr");
        conduit.rely(usr);
        assertEq(conduit.wards(usr), 1);
        conduit.deny(usr);
        assertEq(conduit.wards(usr), 0);
        conduit.addApprover(usr);
        assertEq(conduit.approvers(usr), 1);
        conduit.removeApprover(usr);
        assertEq(conduit.approvers(usr), 0);
        conduit.addOperator(usr);
        assertEq(conduit.operators(usr), 1);
        conduit.removeOperator(usr);
        assertEq(conduit.operators(usr), 0);
    }

    function testFile() public {
        conduit.file("stopped", 1);
        assertEq(conduit.stopped(), 1);
        conduit.file("delay", 1 days);
        assertEq(conduit.delay(), 1 days);
        conduit.file("window", 7 days);
        assertEq(conduit.window(), 7 days);
        vm.expectRevert("SettlementConduit/file-unrecognized-param");
        conduit.file("bad", 1);

        conduit.file(ILK, "capPrimeToCore", 1);
        assertEq(conduit.cap(ILK, SettlementConduit.Leg.PrimeToCore), 1);
        conduit.file(ILK, "capCoreToPrime", 2);
        assertEq(conduit.cap(ILK, SettlementConduit.Leg.CoreToPrime), 2);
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

    // --- Approval ---

    function testApprove() public {
        conduit.file("delay", 1 days);
        vm.expectEmit(true, true, true, true);
        emit SettlementConduit.Approve(1, ILK, SettlementConduit.Path.Draw, 100 * WAD, block.timestamp + 1 days, 0, REF);
        uint256 id = _approve(SettlementConduit.Path.Draw, 100 * WAD, REF, 0);
        assertEq(id, 1);
        assertEq(conduit.count(), 1);

        (
            bytes32 ilk,
            SettlementConduit.Path path,
            SettlementConduit.Status status,
            uint256 wad,
            uint256 eta,
            uint256 prior,
            bytes32 ref,
            address target
        ) = conduit.settlements(id);
        assertEq(ilk, ILK);
        assertEq(uint256(path), uint256(SettlementConduit.Path.Draw));
        assertEq(uint256(status), uint256(SettlementConduit.Status.Pending));
        assertEq(wad, 100 * WAD);
        assertEq(eta, block.timestamp + 1 days);
        assertEq(prior, 0);
        assertEq(ref, REF);
        assertEq(target, address(vault));
        assertEq(conduit.lookup(ILK, SettlementConduit.Leg.PrimeToCore, REF), id);
    }

    function testApproveReverts() public {
        vm.expectRevert("SettlementConduit/not-approver");
        conduit.approve(ILK, SettlementConduit.Path.Draw, 1, REF, 0);

        vm.startPrank(approver);
        vm.expectRevert("SettlementConduit/zero-wad");
        conduit.approve(ILK, SettlementConduit.Path.Draw, 0, REF, 0);
        // Only configured paths can be approved
        vm.expectRevert("SettlementConduit/route-not-set");
        conduit.approve(ILK, SettlementConduit.Path.Pull, 1, REF, 0);
        vm.expectRevert("SettlementConduit/route-not-set");
        conduit.approve("OTHER-ILK", SettlementConduit.Path.Draw, 1, REF, 0);
        vm.expectRevert("SettlementConduit/route-not-set");
        conduit.approve("OTHER-ILK", SettlementConduit.Path.Send, 1, REF, 0);
        vm.expectRevert("SettlementConduit/invalid-prior");
        conduit.approve(ILK, SettlementConduit.Path.Draw, 1, REF, 99);
        conduit.approve(ILK, SettlementConduit.Path.Draw, 1, REF, 0);
        vm.expectRevert("SettlementConduit/ref-already-used");
        conduit.approve(ILK, SettlementConduit.Path.Draw, 1, REF, 0);
        // The same reference is fine for the other direction
        conduit.approve(ILK, SettlementConduit.Path.Send, 1, REF, 0);
        vm.stopPrank();

        // Both Prime-to-Core paths share one reference namespace
        conduit.file(ILK, "pull", buffer);
        vm.prank(approver);
        vm.expectRevert("SettlementConduit/ref-already-used");
        conduit.approve(ILK, SettlementConduit.Path.Pull, 1, REF, 0);

        conduit.file("stopped", 1);
        vm.prank(approver);
        vm.expectRevert("SettlementConduit/stopped");
        conduit.approve(ILK, SettlementConduit.Path.Draw, 1, "other", 0);
    }

    // --- Cancellation ---

    function testCancel() public {
        uint256 id = _approve(SettlementConduit.Path.Draw, 1, REF, 0);
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.cancel(id);

        vm.expectEmit(true, true, true, true);
        emit SettlementConduit.Cancel(id);
        vm.prank(approver);
        conduit.cancel(id);
        assertEq(uint256(_status(id)), uint256(SettlementConduit.Status.Cancelled));
        assertEq(conduit.lookup(ILK, SettlementConduit.Leg.PrimeToCore, REF), 0);

        vm.prank(approver);
        vm.expectRevert("SettlementConduit/not-pending");
        conduit.cancel(id);
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/not-pending");
        conduit.exec(id);

        // The reference is free again, and wards can cancel too, even while stopped
        uint256 id2 = _approve(SettlementConduit.Path.Draw, 1, REF, 0);
        conduit.file("stopped", 1);
        conduit.cancel(id2);
        assertEq(uint256(_status(id2)), uint256(SettlementConduit.Status.Cancelled));
    }

    // --- Closure ---

    function testClose() public {
        uint256 inflow = _approve(SettlementConduit.Path.Draw, 1, REF, 0);
        uint256 payout = _approve(SettlementConduit.Path.Send, 1, REF, inflow);

        // Wards only: approvers cancel, they do not record external settlements
        vm.prank(approver);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.close(inflow);
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/prior-not-done");
        conduit.exec(payout);

        // An executive settled the inflow directly, so governance closes the conduit's record of it
        vm.expectEmit(true, true, true, true);
        emit SettlementConduit.Close(inflow);
        conduit.close(inflow);
        assertEq(uint256(_status(inflow)), uint256(SettlementConduit.Status.Closed));
        // The reference stays consumed and the leg is final
        assertEq(conduit.lookup(ILK, SettlementConduit.Leg.PrimeToCore, REF), inflow);
        vm.prank(approver);
        vm.expectRevert("SettlementConduit/ref-already-used");
        conduit.approve(ILK, SettlementConduit.Path.Draw, 1, REF, 0);
        vm.expectRevert("SettlementConduit/not-pending");
        conduit.close(inflow);
        vm.prank(approver);
        vm.expectRevert("SettlementConduit/not-pending");
        conduit.cancel(inflow);
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/not-pending");
        conduit.exec(inflow);
        // Nothing moved
        assertEq(vault.drawn(), 0);
        assertEq(vat.dai(vow), 0);
        // A closed leg satisfies the dependency of the legs that wait for it, now and at approval
        _exec(payout);
        _approve(SettlementConduit.Path.Send, 1, "later", inflow);

        // Closing stays available while stopped, like cancelling
        uint256 other = _approve(SettlementConduit.Path.Draw, 1, "other", 0);
        conduit.file("stopped", 1);
        conduit.close(other);
        assertEq(uint256(_status(other)), uint256(SettlementConduit.Status.Closed));
        vm.expectRevert("SettlementConduit/not-pending");
        conduit.close(99);
    }

    // --- Execution ---

    function testExecDraw() public {
        uint256 wad = 1_000_000 * WAD;
        uint256 id = _approve(SettlementConduit.Path.Draw, wad, REF, 0);
        uint256 supplyBefore = usds.totalSupply();

        vm.expectEmit(true, true, true, true);
        emit SettlementConduit.Exec(id, ILK, SettlementConduit.Path.Draw, wad, vow);
        _exec(id);

        assertEq(vault.drawn(), wad); // Prime debt increased
        assertEq(vat.dai(vow), wad * RAY); // Core surplus credited
        assertEq(usds.balanceOf(buffer), 0); // USDS only passed through the buffer
        assertEq(usds.balanceOf(address(conduit)), 0); // and through the conduit
        assertEq(vat.dai(address(conduit)), 0);
        assertEq(usds.totalSupply(), supplyBefore); // minted and burned within the leg
        assertEq(uint256(_status(id)), uint256(SettlementConduit.Status.Done));
        (uint256 spentWad, uint256 spentLast) = conduit.spent(ILK, SettlementConduit.Leg.PrimeToCore);
        assertEq(spentWad, wad);
        assertEq(spentLast, block.timestamp);

        // Replay
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/not-pending");
        conduit.exec(id);
    }

    function testExecPull() public {
        // The same Prime also has a pre-funded path: it moves USDS into its buffer itself and nothing is drawn
        conduit.file(ILK, "pull", buffer);
        uint256 wad = 1_000_000 * WAD;
        uint256 id = _approve(SettlementConduit.Path.Pull, wad, REF, 0);

        // Until the Prime funds the buffer the leg cannot execute and stays pending
        vm.prank(operator);
        vm.expectRevert("Usds/insufficient-balance");
        conduit.exec(id);
        assertEq(uint256(_status(id)), uint256(SettlementConduit.Status.Pending));

        _fundBuffer(wad);
        uint256 supplyBefore = usds.totalSupply();
        vm.expectEmit(true, true, true, true);
        emit SettlementConduit.Exec(id, ILK, SettlementConduit.Path.Pull, wad, vow);
        _exec(id);

        assertEq(usds.balanceOf(buffer), 0);
        assertEq(vat.dai(vow), wad * RAY); // Core surplus credited
        assertEq(usds.totalSupply(), supplyBefore - wad); // burned on join
        assertEq(vault.drawn(), wad); // the Prime's own funding draw; the conduit drew nothing
        assertEq(uint256(_status(id)), uint256(SettlementConduit.Status.Done));
        (uint256 spentWad,) = conduit.spent(ILK, SettlementConduit.Leg.PrimeToCore);
        assertEq(spentWad, wad);
    }

    function testExecSend() public {
        uint256 wad = 500_000 * WAD;
        uint256 id = _approve(SettlementConduit.Path.Send, wad, REF, 0);

        vm.expectEmit(true, true, true, true);
        emit SettlementConduit.Exec(id, ILK, SettlementConduit.Path.Send, wad, subProxy);
        _exec(id);

        assertEq(usds.balanceOf(subProxy), wad); // Prime paid
        assertEq(vat.sin(vow), wad * RAY); // booked as Vow sin
        assertEq(vat.dai(vow), 0); // Vow gross dai unchanged
        assertEq(vat.dai(address(conduit)), 0); // the conduit keeps nothing
        assertEq(vat.vice(), wad * RAY);
        assertEq(vat.debt(), wad * RAY);
        assertEq(uint256(_status(id)), uint256(SettlementConduit.Status.Done));
        (uint256 spentWad, uint256 spentLast) = conduit.spent(ILK, SettlementConduit.Leg.CoreToPrime);
        assertEq(spentWad, wad);
        assertEq(spentLast, block.timestamp);
    }

    function testExecSendRecipientOnly() public {
        // A SubProxy without an allocator vault, such as SkyBase or Keel, can be paid but never drawn from
        bytes32 key = "SKYBASE";
        address skybase = makeAddr("skybase");
        conduit.file(key, "send", skybase);
        conduit.file(key, "capCoreToPrime", CAP);
        vm.prank(approver);
        vm.expectRevert("SettlementConduit/route-not-set");
        conduit.approve(key, SettlementConduit.Path.Draw, 1, REF, 0);
        vm.prank(approver);
        vm.expectRevert("SettlementConduit/route-not-set");
        conduit.approve(key, SettlementConduit.Path.Pull, 1, REF, 0);

        // A Core-to-Prime leg stands alone: there is no Prime-to-Core leg to depend on
        uint256 wad = 200_000 * WAD;
        vm.prank(approver);
        uint256 id = conduit.approve(key, SettlementConduit.Path.Send, wad, REF, 0);
        _exec(id);
        assertEq(usds.balanceOf(skybase), wad);
        assertEq(vat.sin(vow), wad * RAY);
        assertEq(uint256(_status(id)), uint256(SettlementConduit.Status.Done));
    }

    function testExecReverts() public {
        uint256 id = _approve(SettlementConduit.Path.Send, 1, REF, 0);

        vm.expectRevert("SettlementConduit/not-operator");
        conduit.exec(id);

        vm.prank(operator);
        vm.expectRevert("SettlementConduit/not-pending");
        conduit.exec(99);

        conduit.file("stopped", 1);
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/stopped");
        conduit.exec(id);
        conduit.file("stopped", 0);

        vat.cage();
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/vat-not-live");
        conduit.exec(id);
    }

    function testExecTransferFailed() public {
        uint256 wad = 100 * WAD;
        uint256 id = _approve(SettlementConduit.Path.Draw, wad, REF, 0);

        // A pull the token does not confirm reverts the whole leg, draw included, and the leg stays pending
        vm.mockCall(
            address(usds),
            abi.encodeWithSelector(UsdsMock.transferFrom.selector, buffer, address(conduit), wad),
            abi.encode(false)
        );
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/transfer-failed");
        conduit.exec(id);
        vm.clearMockedCalls();
        assertEq(vault.drawn(), 0);
        assertEq(usds.balanceOf(buffer), 0);
        assertEq(uint256(_status(id)), uint256(SettlementConduit.Status.Pending));

        // Once the token behaves the leg executes
        _exec(id);
        assertEq(uint256(_status(id)), uint256(SettlementConduit.Status.Done));
    }

    function testExecDelay() public {
        conduit.file("delay", 1 days);
        uint256 id = _approve(SettlementConduit.Path.Send, 1, REF, 0);
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/premature");
        conduit.exec(id);
        vm.warp(block.timestamp + 1 days);
        _exec(id);
    }

    function testExecPrior() public {
        uint256 inflow = _approve(SettlementConduit.Path.Draw, 1, REF, 0);
        uint256 payout = _approve(SettlementConduit.Path.Send, 1, REF, inflow);
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/prior-not-done");
        conduit.exec(payout);
        _exec(inflow);
        _exec(payout);
    }

    function testExecPriorCancelled() public {
        // A dependent leg whose prior was cancelled is stuck until it is cancelled and re-approved with the
        // replacement as prior; its reference is free again after the cancellation
        uint256 inflow = _approve(SettlementConduit.Path.Draw, 1, REF, 0);
        uint256 payout = _approve(SettlementConduit.Path.Send, 1, REF, inflow);
        vm.prank(approver);
        conduit.cancel(inflow);
        uint256 replacement = _approve(SettlementConduit.Path.Draw, 1, REF, 0);
        _exec(replacement);
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/prior-not-done");
        conduit.exec(payout);
        vm.prank(approver);
        conduit.cancel(payout);
        uint256 payout2 = _approve(SettlementConduit.Path.Send, 1, REF, replacement);
        _exec(payout2);
    }

    function testExecRouteChanged() public {
        uint256 payout = _approve(SettlementConduit.Path.Send, 1, REF, 0);
        uint256 inflow = _approve(SettlementConduit.Path.Draw, 1, REF, 0);

        // Changing the path of a leg makes it non-executable
        conduit.file(ILK, "send", makeAddr("newSubProxy"));
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/route-changed");
        conduit.exec(payout);
        // Other paths of the ilk are not affected
        conduit.file(ILK, "pull", buffer);
        _exec(inflow);
        // Restoring the path makes the leg executable again
        conduit.file(ILK, "send", subProxy);
        _exec(payout);

        // Disabling a path counts as a change too
        uint256 inflow2 = _approve(SettlementConduit.Path.Draw, 1, "other", 0);
        conduit.file(ILK, "draw", address(0));
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/route-changed");
        conduit.exec(inflow2);
    }

    function testExecCap() public {
        uint256 a = _approve(SettlementConduit.Path.Send, CAP, "a", 0);
        uint256 b = _approve(SettlementConduit.Path.Send, 1, "b", 0);
        _exec(a);
        // Splitting cannot bypass the aggregate cap within the window
        _expectCapExceeded(b);
        // The other leg has its own cap
        uint256 c = _approve(SettlementConduit.Path.Draw, CAP, "c", 0);
        _exec(c);
        // Next window
        vm.warp((block.timestamp / WINDOW + 1) * WINDOW);
        _exec(b);
    }

    function testExecCapSharedAcrossPaths() public {
        // Both Prime-to-Core paths count against the one Prime-to-Core cap
        conduit.file(ILK, "pull", buffer);
        uint256 a = _approve(SettlementConduit.Path.Draw, CAP, "a", 0);
        uint256 b = _approve(SettlementConduit.Path.Pull, 1, "b", 0);
        _fundBuffer(1);
        _exec(a);
        _expectCapExceeded(b);
        (uint256 spentWad,) = conduit.spent(ILK, SettlementConduit.Leg.PrimeToCore);
        assertEq(spentWad, CAP);
        vm.warp((block.timestamp / WINDOW + 1) * WINDOW);
        _exec(b);
    }

    function testExecCapNoWindow() public {
        conduit.file("window", 0);
        uint256 a = _approve(SettlementConduit.Path.Send, CAP, "a", 0);
        uint256 b = _approve(SettlementConduit.Path.Send, 1, "b", 0);
        _exec(a);
        vm.warp(block.timestamp + 365 days);
        _expectCapExceeded(b);
        // Moving to periodic caps: the lifetime count belongs to an earlier period, so the counter restarts
        conduit.file("window", WINDOW);
        _exec(b);
    }

    function testExecCapWindowChangeKeepsSpent() public {
        uint256 a = _approve(SettlementConduit.Path.Send, CAP, "a", 0);
        uint256 b = _approve(SettlementConduit.Path.Send, 1, "b", 0);
        _exec(a);

        // Filing a new window does not grant a fresh cap by itself
        conduit.file("window", WINDOW * 2);
        _expectCapExceeded(b);
        conduit.file("window", WINDOW / 2);
        _expectCapExceeded(b);
        conduit.file("window", 0);
        _expectCapExceeded(b);

        // A longer window extends the running period past the old boundary
        conduit.file("window", WINDOW * 2);
        vm.warp((block.timestamp / WINDOW + 1) * WINDOW);
        _expectCapExceeded(b);
        // until its own boundary
        vm.warp((block.timestamp / (WINDOW * 2) + 1) * (WINDOW * 2));
        _exec(b);
    }

    function testExecCapWindowShortened() public {
        uint256 a = _approve(SettlementConduit.Path.Send, CAP, "a", 0);
        uint256 b = _approve(SettlementConduit.Path.Send, 1, "b", 0);
        _exec(a);
        uint256 last = block.timestamp;

        // Same period under the shorter window: the counter stands
        conduit.file("window", 7 days);
        vm.warp((last / 7 days + 1) * 7 days - 1);
        _expectCapExceeded(b);
        // Next period under the shorter window: the counter restarts, as the new length means
        vm.warp(block.timestamp + 1);
        _exec(b);
    }

    function testExecCapWindowLengthenedCountsRunningPeriod() public {
        // Documented effect: a longer window counts only the running period's spend. Two full periods execute
        // under the old window; after doubling the window and raising the cap, the doubled period admits
        // the new cap less the running period's spend, not less both periods' spend.
        uint256 start = (block.timestamp / (WINDOW * 2)) * (WINDOW * 2);
        vm.warp(start + 1);
        _exec(_approve(SettlementConduit.Path.Send, CAP, "a", 0));
        vm.warp(start + WINDOW + 1);
        _exec(_approve(SettlementConduit.Path.Send, CAP, "b", 0));

        conduit.file("window", WINDOW * 2);
        conduit.file(ILK, "capCoreToPrime", CAP * 5 / 2);
        uint256 over = _approve(SettlementConduit.Path.Send, CAP * 3 / 2 + 1, "over", 0);
        _expectCapExceeded(over);
        _exec(_approve(SettlementConduit.Path.Send, CAP * 3 / 2, "c", 0));
        (uint256 spentWad,) = conduit.spent(ILK, SettlementConduit.Leg.CoreToPrime);
        assertEq(spentWad, CAP * 5 / 2); // while the doubled period actually saw 3.5 caps
    }

    function testExecCapWindowNonMultipleMovesReset() public {
        // Documented effect: a new window that is not a multiple of the old one can bring the next restart forward
        uint256 start = (block.timestamp / 90 days) * 90 days;
        vm.warp(start + 40 days); // 30-day period [30, 60) and 45-day period [0, 45)
        _exec(_approve(SettlementConduit.Path.Send, CAP, "a", 0));
        uint256 b = _approve(SettlementConduit.Path.Send, 1, "b", 0);

        vm.warp(start + 46 days); // still in the 30-day period, past the 45-day boundary
        _expectCapExceeded(b);
        conduit.file("window", 45 days);
        _exec(b);
    }

    // --- Mom ---

    function testMomStop() public {
        uint256 id = _approve(SettlementConduit.Path.Send, 1, REF, 0);

        vm.prank(makeAddr("nobody"));
        vm.expectRevert("SettlementConduitMom/not-authorized");
        mom.stop();

        vm.prank(hat);
        mom.stop();
        assertEq(conduit.stopped(), 1);
        vm.prank(operator);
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
