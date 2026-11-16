// SPDX-License-Identifier: AGPL-3.0-or-later
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";

import {SettlementConduit} from "../src/SettlementConduit.sol";
import {SettlementConduitMom} from "../src/SettlementConduitMom.sol";
import {VatMock} from "./mocks/VatMock.sol";
import {UsdsMock} from "./mocks/UsdsMock.sol";
import {UsdsJoinMock} from "./mocks/UsdsJoinMock.sol";
import {AllocatorVaultMock} from "./mocks/AllocatorVaultMock.sol";
import {AllocatorBufferMock} from "./mocks/AllocatorBufferMock.sol";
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
    AllocatorBufferMock buffer;
    AllocatorVaultMock vault;
    SettlementConduit conduit;
    SettlementConduitMom mom;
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
        buffer.approve(address(usds), address(conduit), type(uint256).max); // Prime-to-Core: pull from the buffer

        // Configuration
        conduit.file(ILK, "vault", address(vault));
        conduit.file(ILK, "recipient", subProxy);
        conduit.file(ILK, "capPrimeToCore", CAP);
        conduit.file(ILK, "capCoreToPrime", CAP);
        conduit.file("window", WINDOW);
        conduit.addApprover(approver);
        conduit.addOperator(operator);
    }

    function _approve(SettlementConduit.Leg leg, uint256 wad, bytes32 ref, uint256 prior) internal returns (uint256) {
        vm.prank(approver);
        return conduit.approve(ILK, leg, wad, ref, prior);
    }

    function _exec(uint256 id) internal {
        vm.prank(operator);
        conduit.exec(id);
    }

    function _status(uint256 id) internal view returns (SettlementConduit.Status status) {
        (,, status,,,,,) = conduit.settlements(id);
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
        conduit.file(ILK, "recipient", usr);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.file(ILK, "capPrimeToCore", 1);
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

        address usr = makeAddr("usr");
        conduit.file(ILK, "recipient", usr);
        (address vault_, address buffer_, address recipient_) = conduit.routes(ILK);
        assertEq(vault_, address(vault));
        assertEq(buffer_, address(buffer));
        assertEq(recipient_, usr);
        // The buffer follows the vault while one is set
        vm.expectRevert("SettlementConduit/vault-set");
        conduit.file(ILK, "buffer", usr);
        conduit.file(ILK, "vault", address(0));
        (vault_, buffer_,) = conduit.routes(ILK);
        assertEq(vault_, address(0));
        assertEq(buffer_, address(0));
        // Without a vault the buffer is filed directly, and filing a vault again overrides it
        conduit.file(ILK, "buffer", usr);
        (, buffer_,) = conduit.routes(ILK);
        assertEq(buffer_, usr);
        conduit.file(ILK, "vault", address(vault));
        (, buffer_,) = conduit.routes(ILK);
        assertEq(buffer_, address(buffer));
        vm.expectRevert("SettlementConduit/ilk-mismatch");
        conduit.file("OTHER-ILK", "vault", address(vault));
        vm.expectRevert("SettlementConduit/file-unrecognized-param");
        conduit.file(ILK, "bad", usr);
    }

    // --- Approval ---

    function testApprove() public {
        conduit.file("delay", 1 days);
        vm.expectEmit(true, true, true, true);
        emit SettlementConduit.Approve(
            1, ILK, SettlementConduit.Leg.PrimeToCore, 100 * WAD, block.timestamp + 1 days, 0, REF
        );
        uint256 id = _approve(SettlementConduit.Leg.PrimeToCore, 100 * WAD, REF, 0);
        assertEq(id, 1);
        assertEq(conduit.count(), 1);

        (
            bytes32 ilk,
            SettlementConduit.Leg leg,
            SettlementConduit.Status status,
            uint256 wad,
            uint256 eta,
            uint256 prior,
            bytes32 ref,
            bytes32 route
        ) = conduit.settlements(id);
        assertEq(ilk, ILK);
        assertEq(uint256(leg), uint256(SettlementConduit.Leg.PrimeToCore));
        assertEq(uint256(status), uint256(SettlementConduit.Status.Pending));
        assertEq(wad, 100 * WAD);
        assertEq(eta, block.timestamp + 1 days);
        assertEq(prior, 0);
        assertEq(ref, REF);
        assertEq(route, keccak256(abi.encode(address(vault), address(buffer), subProxy)));
        assertEq(conduit.lookup(keccak256(abi.encode(ILK, SettlementConduit.Leg.PrimeToCore, REF))), id);
    }

    function testApproveReverts() public {
        vm.expectRevert("SettlementConduit/not-approver");
        conduit.approve(ILK, SettlementConduit.Leg.PrimeToCore, 1, REF, 0);

        vm.startPrank(approver);
        vm.expectRevert("SettlementConduit/zero-wad");
        conduit.approve(ILK, SettlementConduit.Leg.PrimeToCore, 0, REF, 0);
        vm.expectRevert("SettlementConduit/route-not-set");
        conduit.approve("OTHER-ILK", SettlementConduit.Leg.PrimeToCore, 1, REF, 0);
        vm.expectRevert("SettlementConduit/route-not-set");
        conduit.approve("OTHER-ILK", SettlementConduit.Leg.CoreToPrime, 1, REF, 0);
        vm.expectRevert("SettlementConduit/invalid-prior");
        conduit.approve(ILK, SettlementConduit.Leg.PrimeToCore, 1, REF, 99);
        conduit.approve(ILK, SettlementConduit.Leg.PrimeToCore, 1, REF, 0);
        vm.expectRevert("SettlementConduit/ref-already-used");
        conduit.approve(ILK, SettlementConduit.Leg.PrimeToCore, 1, REF, 0);
        // The same reference is fine for the other leg
        conduit.approve(ILK, SettlementConduit.Leg.CoreToPrime, 1, REF, 0);
        vm.stopPrank();

        conduit.file("stopped", 1);
        vm.prank(approver);
        vm.expectRevert("SettlementConduit/stopped");
        conduit.approve(ILK, SettlementConduit.Leg.PrimeToCore, 1, "other", 0);
    }

    // --- Cancellation ---

    function testCancel() public {
        uint256 id = _approve(SettlementConduit.Leg.PrimeToCore, 1, REF, 0);
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/not-authorized");
        conduit.cancel(id);

        vm.expectEmit(true, true, true, true);
        emit SettlementConduit.Cancel(id);
        vm.prank(approver);
        conduit.cancel(id);
        assertEq(uint256(_status(id)), uint256(SettlementConduit.Status.Cancelled));
        assertEq(conduit.lookup(keccak256(abi.encode(ILK, SettlementConduit.Leg.PrimeToCore, REF))), 0);

        vm.prank(approver);
        vm.expectRevert("SettlementConduit/not-pending");
        conduit.cancel(id);
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/not-pending");
        conduit.exec(id);

        // The reference is free again, and wards can cancel too, even while stopped
        uint256 id2 = _approve(SettlementConduit.Leg.PrimeToCore, 1, REF, 0);
        conduit.file("stopped", 1);
        conduit.cancel(id2);
        assertEq(uint256(_status(id2)), uint256(SettlementConduit.Status.Cancelled));
    }

    // --- Execution ---

    function testExecPrimeToCore() public {
        uint256 wad = 1_000_000 * WAD;
        uint256 id = _approve(SettlementConduit.Leg.PrimeToCore, wad, REF, 0);
        uint256 supplyBefore = usds.totalSupply();

        vm.expectEmit(true, true, true, true);
        emit SettlementConduit.Exec(id, ILK, SettlementConduit.Leg.PrimeToCore, wad, vow);
        _exec(id);

        assertEq(vault.drawn(), wad); // Prime debt increased
        assertEq(vat.dai(vow), wad * RAY); // Core surplus credited
        assertEq(usds.balanceOf(address(buffer)), 0); // USDS only passed through the buffer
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

    function testExecCoreToPrime() public {
        uint256 wad = 500_000 * WAD;
        uint256 id = _approve(SettlementConduit.Leg.CoreToPrime, wad, REF, 0);

        vm.expectEmit(true, true, true, true);
        emit SettlementConduit.Exec(id, ILK, SettlementConduit.Leg.CoreToPrime, wad, subProxy);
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

    function testExecCoreToPrimeRecipientOnly() public {
        // A SubProxy without an allocator vault, such as SkyBase or Keel, can be paid but never drawn from
        bytes32 key = "SKYBASE";
        address skybase = makeAddr("skybase");
        conduit.file(key, "recipient", skybase);
        conduit.file(key, "capCoreToPrime", CAP);
        vm.prank(approver);
        vm.expectRevert("SettlementConduit/route-not-set");
        conduit.approve(key, SettlementConduit.Leg.PrimeToCore, 1, REF, 0);

        // A Core-to-Prime leg stands alone: there is no Prime-to-Core leg to depend on
        uint256 wad = 200_000 * WAD;
        vm.prank(approver);
        uint256 id = conduit.approve(key, SettlementConduit.Leg.CoreToPrime, wad, REF, 0);
        _exec(id);
        assertEq(usds.balanceOf(skybase), wad);
        assertEq(vat.sin(vow), wad * RAY);
        assertEq(uint256(_status(id)), uint256(SettlementConduit.Status.Done));
    }

    function testExecPrimeToCorePrimeFunded() public {
        // A Prime that operates its vault through its own controller funds the buffer itself; nothing is drawn
        bytes32 key = "ALLOCATOR-ALM-A";
        AllocatorBufferMock almBuffer = new AllocatorBufferMock();
        almBuffer.approve(address(usds), address(conduit), type(uint256).max);
        conduit.file(key, "buffer", address(almBuffer));
        conduit.file(key, "capPrimeToCore", CAP);
        uint256 wad = 1_000_000 * WAD;
        vm.prank(approver);
        uint256 id = conduit.approve(key, SettlementConduit.Leg.PrimeToCore, wad, REF, 0);

        // Until the Prime funds the buffer the leg cannot execute and stays pending
        vm.prank(operator);
        vm.expectRevert("Usds/insufficient-balance");
        conduit.exec(id);
        assertEq(uint256(_status(id)), uint256(SettlementConduit.Status.Pending));

        // The Prime draws through its own controller, under its own rate limits, and leaves the amount in its buffer
        AllocatorVaultMock almVault = new AllocatorVaultMock(address(usdsJoin), key, address(almBuffer));
        vat.rely(address(almVault));
        almVault.draw(wad);
        uint256 supplyBefore = usds.totalSupply();
        vm.expectEmit(true, true, true, true);
        emit SettlementConduit.Exec(id, key, SettlementConduit.Leg.PrimeToCore, wad, vow);
        _exec(id);

        assertEq(usds.balanceOf(address(almBuffer)), 0);
        assertEq(vat.dai(vow), wad * RAY); // Core surplus credited
        assertEq(usds.totalSupply(), supplyBefore - wad); // burned on join
        assertEq(almVault.drawn(), wad); // the Prime's own draw; the conduit drew nothing
        assertEq(vault.drawn(), 0);
        assertEq(uint256(_status(id)), uint256(SettlementConduit.Status.Done));
    }

    function testExecReverts() public {
        uint256 id = _approve(SettlementConduit.Leg.CoreToPrime, 1, REF, 0);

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
        uint256 id = _approve(SettlementConduit.Leg.PrimeToCore, wad, REF, 0);

        // A pull the token does not confirm reverts the whole leg, draw included, and the leg stays pending
        vm.mockCall(
            address(usds),
            abi.encodeWithSelector(UsdsMock.transferFrom.selector, address(buffer), address(conduit), wad),
            abi.encode(false)
        );
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/transfer-failed");
        conduit.exec(id);
        vm.clearMockedCalls();
        assertEq(vault.drawn(), 0);
        assertEq(usds.balanceOf(address(buffer)), 0);
        assertEq(uint256(_status(id)), uint256(SettlementConduit.Status.Pending));

        // Once the token behaves the leg executes
        _exec(id);
        assertEq(uint256(_status(id)), uint256(SettlementConduit.Status.Done));
    }

    function testExecDelay() public {
        conduit.file("delay", 1 days);
        uint256 id = _approve(SettlementConduit.Leg.CoreToPrime, 1, REF, 0);
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/premature");
        conduit.exec(id);
        vm.warp(block.timestamp + 1 days);
        _exec(id);
    }

    function testExecPrior() public {
        uint256 inflow = _approve(SettlementConduit.Leg.PrimeToCore, 1, REF, 0);
        uint256 payout = _approve(SettlementConduit.Leg.CoreToPrime, 1, REF, inflow);
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/prior-not-done");
        conduit.exec(payout);
        _exec(inflow);
        _exec(payout);
    }

    function testExecRouteChanged() public {
        uint256 id = _approve(SettlementConduit.Leg.CoreToPrime, 1, REF, 0);
        conduit.file(ILK, "recipient", makeAddr("newSubProxy"));
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/route-changed");
        conduit.exec(id);
        // Restoring the route makes the leg executable again
        conduit.file(ILK, "recipient", subProxy);
        _exec(id);
    }

    function testExecCap() public {
        uint256 a = _approve(SettlementConduit.Leg.CoreToPrime, CAP, "a", 0);
        uint256 b = _approve(SettlementConduit.Leg.CoreToPrime, 1, "b", 0);
        _exec(a);
        // Splitting cannot bypass the aggregate cap within the window
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/cap-exceeded");
        conduit.exec(b);
        // The other leg has its own cap
        uint256 c = _approve(SettlementConduit.Leg.PrimeToCore, CAP, "c", 0);
        _exec(c);
        // Next window
        vm.warp((block.timestamp / WINDOW + 1) * WINDOW);
        _exec(b);
    }

    function testExecCapNoWindow() public {
        conduit.file("window", 0);
        uint256 a = _approve(SettlementConduit.Leg.CoreToPrime, CAP, "a", 0);
        uint256 b = _approve(SettlementConduit.Leg.CoreToPrime, 1, "b", 0);
        _exec(a);
        vm.warp(block.timestamp + 365 days);
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/cap-exceeded");
        conduit.exec(b);
        // Moving to periodic caps: the lifetime count belongs to an earlier period, so the counter restarts
        conduit.file("window", WINDOW);
        _exec(b);
    }

    function testExecCapWindowChangeKeepsSpent() public {
        uint256 a = _approve(SettlementConduit.Leg.CoreToPrime, CAP, "a", 0);
        uint256 b = _approve(SettlementConduit.Leg.CoreToPrime, 1, "b", 0);
        _exec(a);

        // Filing a new window does not grant a fresh cap by itself
        conduit.file("window", WINDOW * 2);
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/cap-exceeded");
        conduit.exec(b);
        conduit.file("window", WINDOW / 2);
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/cap-exceeded");
        conduit.exec(b);
        conduit.file("window", 0);
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/cap-exceeded");
        conduit.exec(b);

        // A longer window extends the running period past the old boundary
        conduit.file("window", WINDOW * 2);
        vm.warp((block.timestamp / WINDOW + 1) * WINDOW);
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/cap-exceeded");
        conduit.exec(b);
        // until its own boundary
        vm.warp((block.timestamp / (WINDOW * 2) + 1) * (WINDOW * 2));
        _exec(b);
    }

    function testExecCapWindowShortened() public {
        uint256 a = _approve(SettlementConduit.Leg.CoreToPrime, CAP, "a", 0);
        uint256 b = _approve(SettlementConduit.Leg.CoreToPrime, 1, "b", 0);
        _exec(a);
        uint256 last = block.timestamp;

        // Same period under the shorter window: the counter stands
        conduit.file("window", 7 days);
        vm.warp((last / 7 days + 1) * 7 days - 1);
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/cap-exceeded");
        conduit.exec(b);
        // Next period under the shorter window: the counter restarts, as the new length means
        vm.warp(block.timestamp + 1);
        _exec(b);
    }

    // --- Mom ---

    function testMomStop() public {
        uint256 id = _approve(SettlementConduit.Leg.CoreToPrime, 1, REF, 0);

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
