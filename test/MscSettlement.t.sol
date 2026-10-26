// SPDX-License-Identifier: AGPL-3.0-or-later
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

import {MscSettlement} from "../src/MscSettlement.sol";
import {MscSettlementMom} from "../src/MscSettlementMom.sol";
import {VatMock} from "./mocks/VatMock.sol";
import {UsdsMock} from "./mocks/UsdsMock.sol";
import {UsdsJoinMock} from "./mocks/UsdsJoinMock.sol";
import {AllocatorVaultMock} from "./mocks/AllocatorVaultMock.sol";
import {AllocatorBufferMock} from "./mocks/AllocatorBufferMock.sol";
import {AuthorityMock} from "./mocks/AuthorityMock.sol";

contract MscSettlementTest is Test {
    uint256 constant WAD = 10 ** 18;
    uint256 constant RAY = 10 ** 27;
    bytes32 constant ILK = "ALLOCATOR-PRIME-A";
    bytes32 constant REF = "2026-09";
    uint256 constant CAP = 10_000_000 * WAD;
    uint256 constant WINDOW = 30 days;

    VatMock vat;
    UsdsMock usds;
    UsdsJoinMock usdsJoin;
    AllocatorBufferMock buffer;
    AllocatorVaultMock vault;
    MscSettlement msc;
    MscSettlementMom mom;
    AuthorityMock chief;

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

        // Prime allocation system
        buffer = new AllocatorBufferMock();
        vault = new AllocatorVaultMock(address(usdsJoin), ILK, address(buffer));
        vat.rely(address(vault));

        // Module and Mom
        msc = new MscSettlement(address(usdsJoin), vow);
        mom = new MscSettlementMom(address(msc));
        chief = new AuthorityMock();
        chief.lift(hat);
        mom.setAuthority(address(chief));
        msc.rely(address(mom));

        // Permissions the module needs
        vat.rely(address(msc)); // Core-to-Prime: Vat.suck
        vault.rely(address(msc)); // Prime-to-Core: AllocatorVault.draw
        buffer.approve(address(usds), address(msc), type(uint256).max); // Prime-to-Core: pull from the buffer

        // Configuration
        msc.file(ILK, "vault", address(vault));
        msc.file(ILK, "recipient", subProxy);
        msc.file(ILK, "capPrimeToCore", CAP);
        msc.file(ILK, "capCoreToPrime", CAP);
        msc.file("window", WINDOW);
        msc.addApprover(approver);
        msc.addOperator(operator);
    }

    function _approve(MscSettlement.Leg leg, uint256 wad, bytes32 ref, uint256 prior) internal returns (uint256) {
        vm.prank(approver);
        return msc.approve(ILK, leg, wad, ref, prior);
    }

    function _exec(uint256 id) internal {
        vm.prank(operator);
        msc.exec(id);
    }

    function _status(uint256 id) internal view returns (MscSettlement.Status status) {
        (,, status,,,,,) = msc.settlements(id);
    }

    // --- Constructor ---

    function testConstructor() public view {
        assertEq(address(msc.vat()), address(vat));
        assertEq(address(msc.usds()), address(usds));
        assertEq(address(msc.usdsJoin()), address(usdsJoin));
        assertEq(msc.vow(), vow);
        assertEq(msc.wards(address(this)), 1);
        assertEq(vat.can(address(msc), address(usdsJoin)), 1);
        assertEq(usds.allowance(address(msc), address(usdsJoin)), type(uint256).max);
    }

    // --- Administration ---

    function testAuth() public {
        address usr = makeAddr("usr");
        vm.startPrank(usr);
        vm.expectRevert("MscSettlement/not-authorized");
        msc.rely(usr);
        vm.expectRevert("MscSettlement/not-authorized");
        msc.deny(usr);
        vm.expectRevert("MscSettlement/not-authorized");
        msc.addApprover(usr);
        vm.expectRevert("MscSettlement/not-authorized");
        msc.removeApprover(usr);
        vm.expectRevert("MscSettlement/not-authorized");
        msc.addOperator(usr);
        vm.expectRevert("MscSettlement/not-authorized");
        msc.removeOperator(usr);
        vm.expectRevert("MscSettlement/not-authorized");
        msc.file("delay", 1);
        vm.expectRevert("MscSettlement/not-authorized");
        msc.file(ILK, "recipient", usr);
        vm.expectRevert("MscSettlement/not-authorized");
        msc.file(ILK, "capPrimeToCore", 1);
        vm.stopPrank();
    }

    function testRoles() public {
        address usr = makeAddr("usr");
        msc.rely(usr);
        assertEq(msc.wards(usr), 1);
        msc.deny(usr);
        assertEq(msc.wards(usr), 0);
        msc.addApprover(usr);
        assertEq(msc.approvers(usr), 1);
        msc.removeApprover(usr);
        assertEq(msc.approvers(usr), 0);
        msc.addOperator(usr);
        assertEq(msc.operators(usr), 1);
        msc.removeOperator(usr);
        assertEq(msc.operators(usr), 0);
    }

    function testFile() public {
        msc.file("stopped", 1);
        assertEq(msc.stopped(), 1);
        msc.file("delay", 1 days);
        assertEq(msc.delay(), 1 days);
        msc.file("window", 7 days);
        assertEq(msc.window(), 7 days);
        vm.expectRevert("MscSettlement/file-unrecognized-param");
        msc.file("bad", 1);

        msc.file(ILK, "capPrimeToCore", 1);
        assertEq(msc.cap(ILK, MscSettlement.Leg.PrimeToCore), 1);
        msc.file(ILK, "capCoreToPrime", 2);
        assertEq(msc.cap(ILK, MscSettlement.Leg.CoreToPrime), 2);
        vm.expectRevert("MscSettlement/file-unrecognized-param");
        msc.file(ILK, "bad", 1);

        address usr = makeAddr("usr");
        msc.file(ILK, "recipient", usr);
        (address vault_, address buffer_, address recipient_) = msc.routes(ILK);
        assertEq(vault_, address(vault));
        assertEq(buffer_, address(buffer));
        assertEq(recipient_, usr);
        msc.file(ILK, "vault", address(0));
        (vault_, buffer_,) = msc.routes(ILK);
        assertEq(vault_, address(0));
        assertEq(buffer_, address(0));
        vm.expectRevert("MscSettlement/ilk-mismatch");
        msc.file("OTHER-ILK", "vault", address(vault));
        vm.expectRevert("MscSettlement/file-unrecognized-param");
        msc.file(ILK, "bad", usr);
    }

    // --- Approval ---

    function testApprove() public {
        msc.file("delay", 1 days);
        vm.expectEmit(true, true, true, true);
        emit MscSettlement.Approve(1, ILK, MscSettlement.Leg.PrimeToCore, 100 * WAD, block.timestamp + 1 days, 0, REF);
        uint256 id = _approve(MscSettlement.Leg.PrimeToCore, 100 * WAD, REF, 0);
        assertEq(id, 1);
        assertEq(msc.count(), 1);

        (
            bytes32 ilk,
            MscSettlement.Leg leg,
            MscSettlement.Status status,
            uint256 wad,
            uint256 eta,
            uint256 prior,
            bytes32 ref,
            bytes32 route
        ) = msc.settlements(id);
        assertEq(ilk, ILK);
        assertEq(uint256(leg), uint256(MscSettlement.Leg.PrimeToCore));
        assertEq(uint256(status), uint256(MscSettlement.Status.Pending));
        assertEq(wad, 100 * WAD);
        assertEq(eta, block.timestamp + 1 days);
        assertEq(prior, 0);
        assertEq(ref, REF);
        assertEq(route, keccak256(abi.encode(address(vault), address(buffer), subProxy)));
        assertEq(msc.lookup(keccak256(abi.encode(ILK, MscSettlement.Leg.PrimeToCore, REF))), id);
    }

    function testApproveReverts() public {
        vm.expectRevert("MscSettlement/not-approver");
        msc.approve(ILK, MscSettlement.Leg.PrimeToCore, 1, REF, 0);

        vm.startPrank(approver);
        vm.expectRevert("MscSettlement/zero-wad");
        msc.approve(ILK, MscSettlement.Leg.PrimeToCore, 0, REF, 0);
        vm.expectRevert("MscSettlement/route-not-set");
        msc.approve("OTHER-ILK", MscSettlement.Leg.PrimeToCore, 1, REF, 0);
        vm.expectRevert("MscSettlement/route-not-set");
        msc.approve("OTHER-ILK", MscSettlement.Leg.CoreToPrime, 1, REF, 0);
        vm.expectRevert("MscSettlement/invalid-prior");
        msc.approve(ILK, MscSettlement.Leg.PrimeToCore, 1, REF, 99);
        msc.approve(ILK, MscSettlement.Leg.PrimeToCore, 1, REF, 0);
        vm.expectRevert("MscSettlement/ref-already-used");
        msc.approve(ILK, MscSettlement.Leg.PrimeToCore, 1, REF, 0);
        // The same reference is fine for the other leg
        msc.approve(ILK, MscSettlement.Leg.CoreToPrime, 1, REF, 0);
        vm.stopPrank();

        msc.file("stopped", 1);
        vm.prank(approver);
        vm.expectRevert("MscSettlement/stopped");
        msc.approve(ILK, MscSettlement.Leg.PrimeToCore, 1, "other", 0);
    }

    function testApproveRecipientOnlyRoute() public {
        bytes32 key = "DEMAND-SIDE-BUFFER";
        msc.file(key, "recipient", makeAddr("multisig"));
        vm.startPrank(approver);
        msc.approve(key, MscSettlement.Leg.CoreToPrime, 1, REF, 0);
        vm.expectRevert("MscSettlement/route-not-set");
        msc.approve(key, MscSettlement.Leg.PrimeToCore, 1, REF, 0);
        vm.stopPrank();
    }

    // --- Cancellation ---

    function testCancel() public {
        uint256 id = _approve(MscSettlement.Leg.PrimeToCore, 1, REF, 0);
        vm.prank(operator);
        vm.expectRevert("MscSettlement/not-authorized");
        msc.cancel(id);

        vm.expectEmit(true, true, true, true);
        emit MscSettlement.Cancel(id);
        vm.prank(approver);
        msc.cancel(id);
        assertEq(uint256(_status(id)), uint256(MscSettlement.Status.Cancelled));
        assertEq(msc.lookup(keccak256(abi.encode(ILK, MscSettlement.Leg.PrimeToCore, REF))), 0);

        vm.prank(approver);
        vm.expectRevert("MscSettlement/not-pending");
        msc.cancel(id);
        vm.prank(operator);
        vm.expectRevert("MscSettlement/not-pending");
        msc.exec(id);

        // The reference is free again, and wards can cancel too, even while stopped
        uint256 id2 = _approve(MscSettlement.Leg.PrimeToCore, 1, REF, 0);
        msc.file("stopped", 1);
        msc.cancel(id2);
        assertEq(uint256(_status(id2)), uint256(MscSettlement.Status.Cancelled));
    }

    // --- Execution ---

    function testExecPrimeToCore() public {
        uint256 wad = 1_000_000 * WAD;
        uint256 id = _approve(MscSettlement.Leg.PrimeToCore, wad, REF, 0);
        uint256 supplyBefore = usds.totalSupply();

        vm.expectEmit(true, true, true, true);
        emit MscSettlement.Exec(id, ILK, MscSettlement.Leg.PrimeToCore, wad, vow);
        _exec(id);

        assertEq(vault.drawn(), wad); // Prime debt increased
        assertEq(vat.dai(vow), wad * RAY); // Core surplus credited
        assertEq(usds.balanceOf(address(buffer)), 0); // USDS only passed through the buffer
        assertEq(usds.balanceOf(address(msc)), 0); // and through the module
        assertEq(vat.dai(address(msc)), 0);
        assertEq(usds.totalSupply(), supplyBefore); // minted and burned within the leg
        assertEq(uint256(_status(id)), uint256(MscSettlement.Status.Done));
        assertEq(msc.spent(ILK, MscSettlement.Leg.PrimeToCore, block.timestamp / WINDOW), wad);

        // Replay
        vm.prank(operator);
        vm.expectRevert("MscSettlement/not-pending");
        msc.exec(id);
    }

    function testExecCoreToPrime() public {
        uint256 wad = 500_000 * WAD;
        uint256 id = _approve(MscSettlement.Leg.CoreToPrime, wad, REF, 0);

        vm.expectEmit(true, true, true, true);
        emit MscSettlement.Exec(id, ILK, MscSettlement.Leg.CoreToPrime, wad, subProxy);
        _exec(id);

        assertEq(usds.balanceOf(subProxy), wad); // Prime paid
        assertEq(vat.sin(vow), wad * RAY); // booked as Vow sin
        assertEq(vat.dai(vow), 0); // Vow gross dai unchanged
        assertEq(vat.dai(address(msc)), 0); // the module keeps nothing
        assertEq(vat.vice(), wad * RAY);
        assertEq(vat.debt(), wad * RAY);
        assertEq(uint256(_status(id)), uint256(MscSettlement.Status.Done));
        assertEq(msc.spent(ILK, MscSettlement.Leg.CoreToPrime, block.timestamp / WINDOW), wad);
    }

    function testExecReverts() public {
        uint256 id = _approve(MscSettlement.Leg.CoreToPrime, 1, REF, 0);

        vm.expectRevert("MscSettlement/not-operator");
        msc.exec(id);

        vm.prank(operator);
        vm.expectRevert("MscSettlement/not-pending");
        msc.exec(99);

        msc.file("stopped", 1);
        vm.prank(operator);
        vm.expectRevert("MscSettlement/stopped");
        msc.exec(id);
        msc.file("stopped", 0);

        vat.cage();
        vm.prank(operator);
        vm.expectRevert("MscSettlement/vat-not-live");
        msc.exec(id);
    }

    function testExecDelay() public {
        msc.file("delay", 1 days);
        uint256 id = _approve(MscSettlement.Leg.CoreToPrime, 1, REF, 0);
        vm.prank(operator);
        vm.expectRevert("MscSettlement/premature");
        msc.exec(id);
        vm.warp(block.timestamp + 1 days);
        _exec(id);
    }

    function testExecPrior() public {
        uint256 inflow = _approve(MscSettlement.Leg.PrimeToCore, 1, REF, 0);
        uint256 payout = _approve(MscSettlement.Leg.CoreToPrime, 1, REF, inflow);
        vm.prank(operator);
        vm.expectRevert("MscSettlement/prior-not-done");
        msc.exec(payout);
        _exec(inflow);
        _exec(payout);
    }

    function testExecRouteChanged() public {
        uint256 id = _approve(MscSettlement.Leg.CoreToPrime, 1, REF, 0);
        msc.file(ILK, "recipient", makeAddr("newSubProxy"));
        vm.prank(operator);
        vm.expectRevert("MscSettlement/route-changed");
        msc.exec(id);
        // Restoring the route makes the leg executable again
        msc.file(ILK, "recipient", subProxy);
        _exec(id);
    }

    function testExecCap() public {
        uint256 a = _approve(MscSettlement.Leg.CoreToPrime, CAP, "a", 0);
        uint256 b = _approve(MscSettlement.Leg.CoreToPrime, 1, "b", 0);
        _exec(a);
        // Splitting cannot bypass the aggregate cap within the window
        vm.prank(operator);
        vm.expectRevert("MscSettlement/cap-exceeded");
        msc.exec(b);
        // The other leg has its own cap
        uint256 c = _approve(MscSettlement.Leg.PrimeToCore, CAP, "c", 0);
        _exec(c);
        // Next window
        vm.warp((block.timestamp / WINDOW + 1) * WINDOW);
        _exec(b);
    }

    function testExecCapNoWindow() public {
        msc.file("window", 0);
        uint256 a = _approve(MscSettlement.Leg.CoreToPrime, CAP, "a", 0);
        uint256 b = _approve(MscSettlement.Leg.CoreToPrime, 1, "b", 0);
        _exec(a);
        vm.warp(block.timestamp + 365 days);
        vm.prank(operator);
        vm.expectRevert("MscSettlement/cap-exceeded");
        msc.exec(b);
    }

    // --- Mom ---

    function testMomStop() public {
        uint256 id = _approve(MscSettlement.Leg.CoreToPrime, 1, REF, 0);

        vm.prank(makeAddr("nobody"));
        vm.expectRevert("MscSettlementMom/not-authorized");
        mom.stop();

        vm.prank(hat);
        mom.stop();
        assertEq(msc.stopped(), 1);
        vm.prank(operator);
        vm.expectRevert("MscSettlement/stopped");
        msc.exec(id);

        // Restarting is a regular governance action
        msc.file("stopped", 0);
        _exec(id);

        // The owner can stop as well
        mom.stop();
        assertEq(msc.stopped(), 1);
    }

    function testMomAdmin() public {
        address usr = makeAddr("usr");
        vm.prank(usr);
        vm.expectRevert("MscSettlementMom/only-owner");
        mom.setOwner(usr);
        vm.prank(usr);
        vm.expectRevert("MscSettlementMom/only-owner");
        mom.setAuthority(usr);
        mom.setAuthority(usr);
        assertEq(mom.authority(), usr);
        mom.setOwner(usr);
        assertEq(mom.owner(), usr);
    }
}
