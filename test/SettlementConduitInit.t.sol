// SPDX-License-Identifier: AGPL-3.0-or-later
pragma solidity 0.8.24;

import {DssTest, MCD, DssInstance} from "dss-test/DssTest.sol";

import {SettlementConduit} from "../src/SettlementConduit.sol";
import {SettlementConduitMom} from "../src/SettlementConduitMom.sol";
import {SettlementConduitDeploy} from "../deploy/SettlementConduitDeploy.sol";
import {SettlementConduitInstance} from "../deploy/SettlementConduitInstance.sol";
import {
    SettlementConduitInit,
    SettlementConduitConfig,
    SettlementConduitRouteConfig
} from "../deploy/SettlementConduitInit.sol";
import {SettlementConduitPrimeInit, SettlementConduitPrimeConfig} from "../deploy/SettlementConduitPrimeInit.sol";

interface ChiefLike {
    function hat() external view returns (address);
}

interface GemLike {
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
}

interface AllocatorRolesLike {
    function canCall(bytes32 ilk, address caller, address target, bytes4 sig) external view returns (bool);
}

interface AllocatorVaultLike {
    function wards(address usr) external view returns (uint256);
    function roles() external view returns (address);
    function draw(uint256 wad) external;
}

/// @dev Mainnet fork: deploys with the real Core, initializes as the PauseProxy and Spark's SubProxy would, and runs
///      full settlements against the production Vat, UsdsJoin and Spark allocator vault, drawn and pre-funded.
contract SettlementConduitInitTest is DssTest {
    address constant LOG = 0xdA0Ab1e0017DEbCd72Be8599041a2aa3bA7e740F;
    bytes32 constant SPARK_ILK = "ALLOCATOR-SPARK-A";
    bytes32 constant CONDUIT_KEY = "SETTLEMENT_CONDUIT";
    bytes32 constant MOM_KEY = "SETTLEMENT_CONDUIT_MOM";
    uint256 constant DELAY = 1 days;
    uint256 constant WINDOW = 30 days;
    uint256 constant CAP = 50_000_000 * WAD;
    uint8 constant DRAW_ROLE = 42;

    DssInstance dss;
    address pauseProxy;
    address chief;
    address usdsJoin;
    GemLike usds;
    address roles;
    address sparkSubProxy;
    address sparkVault;
    address sparkBuffer;

    SettlementConduitInstance inst;
    SettlementConduit conduit;
    SettlementConduitMom mom;

    address approver = makeAddr("approver");
    address operator = makeAddr("operator");

    function setUp() public {
        vm.createSelectFork("mainnet");
        dss = MCD.loadFromChainlog(LOG);
        pauseProxy = dss.chainlog.getAddress("MCD_PAUSE_PROXY");
        chief = dss.chainlog.getAddress("MCD_ADM");
        usdsJoin = dss.chainlog.getAddress("USDS_JOIN");
        usds = GemLike(dss.chainlog.getAddress("USDS"));
        roles = dss.chainlog.getAddress("ALLOCATOR_ROLES");
        sparkSubProxy = dss.chainlog.getAddress("SPARK_SUBPROXY");
        sparkVault = dss.chainlog.getAddress("ALLOCATOR_SPARK_A_VAULT");
        sparkBuffer = dss.chainlog.getAddress("ALLOCATOR_SPARK_A_BUFFER");

        inst = SettlementConduitDeploy.deploy(address(this), pauseProxy, usdsJoin, address(dss.vow));
        conduit = SettlementConduit(inst.conduit);
        mom = SettlementConduitMom(inst.mom);
    }

    // --- Helpers ---

    function _config() internal view returns (SettlementConduitConfig memory cfg) {
        cfg.conduitKey = CONDUIT_KEY;
        cfg.momKey = MOM_KEY;
        cfg.delay = DELAY;
        cfg.window = WINDOW;
        cfg.approvers = new address[](1);
        cfg.approvers[0] = approver;
        cfg.operators = new address[](1);
        cfg.operators[0] = operator;
    }

    /// @dev Spark drawn by the conduit and paid
    function _sparkRoute() internal view returns (SettlementConduitRouteConfig memory cfg) {
        cfg.ilk = SPARK_ILK;
        cfg.vault = sparkVault;
        cfg.recipient = sparkSubProxy;
        cfg.capPrimeToCore = CAP;
        cfg.capCoreToPrime = CAP;
    }

    /// @dev Spark funding its buffer itself and paid
    function _sparkPreFundedRoute() internal view returns (SettlementConduitRouteConfig memory cfg) {
        cfg.ilk = SPARK_ILK;
        cfg.buffer = sparkBuffer;
        cfg.recipient = sparkSubProxy;
        cfg.capPrimeToCore = CAP;
        cfg.capCoreToPrime = CAP;
    }

    /// @dev What Spark's SubProxy grants, with or without draw access
    function _sparkPrimeConfig(address vault) internal view returns (SettlementConduitPrimeConfig memory cfg) {
        cfg.ilk = SPARK_ILK;
        cfg.chainlog = LOG;
        cfg.conduitKey = CONDUIT_KEY;
        cfg.conduit = inst.conduit;
        cfg.vault = vault;
        cfg.buffer = sparkBuffer;
        cfg.role = DRAW_ROLE;
        cfg.allowance = type(uint256).max;
    }

    /// @dev External so that `vm.expectRevert` applies to the whole init rather than to its first external call
    function _init(SettlementConduitInstance memory inst_, SettlementConduitConfig memory cfg) external {
        vm.startPrank(pauseProxy);
        SettlementConduitInit.init(dss, inst_, cfg);
        vm.stopPrank();
    }

    function _initRoute(SettlementConduitRouteConfig memory cfg) external {
        vm.startPrank(pauseProxy);
        // Apply the prank once, so a revert in `initRoute` before its first call does not leave it dangling
        dss.chainlog.getAddress("MCD_PAUSE_PROXY");
        SettlementConduitInit.initRoute(dss, inst, cfg);
        vm.stopPrank();
    }

    function _primeInit(SettlementConduitPrimeConfig memory cfg) external {
        vm.startPrank(sparkSubProxy);
        dss.chainlog.getAddress("MCD_PAUSE_PROXY");
        SettlementConduitPrimeInit.init(cfg);
        vm.stopPrank();
    }

    function _primeRevoke(SettlementConduitPrimeConfig memory cfg) external {
        vm.startPrank(sparkSubProxy);
        dss.chainlog.getAddress("MCD_PAUSE_PROXY");
        SettlementConduitPrimeInit.revoke(cfg);
        vm.stopPrank();
    }

    function _initSpark() internal {
        this._init(inst, _config());
        this._initRoute(_sparkRoute());
        this._primeInit(_sparkPrimeConfig(sparkVault));
    }

    function _initSparkPreFunded() internal {
        this._init(inst, _config());
        this._initRoute(_sparkPreFundedRoute());
        this._primeInit(_sparkPrimeConfig(address(0)));
    }

    /// @dev Lifts the ilk and global debt ceilings when the live state leaves no room for `rad`, so the test does not
    ///      depend on Spark's utilisation at the forked block. Values are read before each prank, which the next call
    ///      consumes, getter or not.
    function _ensureHeadroom(uint256 rad) internal {
        (uint256 Art, uint256 rate,, uint256 line,) = dss.vat.ilks(SPARK_ILK);
        if (Art * rate + rad > line) {
            uint256 newLine = Art * rate + rad;
            vm.prank(pauseProxy);
            dss.vat.file(SPARK_ILK, "line", newLine);
        }
        uint256 debt = dss.vat.debt();
        uint256 Line = dss.vat.Line();
        if (debt + rad > Line) {
            uint256 newLine = debt + rad;
            vm.prank(pauseProxy);
            dss.vat.file("Line", newLine);
        }
    }

    function _divup(uint256 x, uint256 y) internal pure returns (uint256) {
        return x == 0 ? 0 : (x - 1) / y + 1;
    }

    function _canDraw() internal view returns (bool) {
        return AllocatorRolesLike(roles).canCall(SPARK_ILK, inst.conduit, sparkVault, AllocatorVaultLike.draw.selector);
    }

    // --- Deploy ---

    function testDeploy() public view {
        assertEq(conduit.wards(pauseProxy), 1);
        assertEq(conduit.wards(address(this)), 0);
        assertEq(address(conduit.vat()), address(dss.vat));
        assertEq(address(conduit.usdsJoin()), usdsJoin);
        assertEq(address(conduit.usds()), address(usds));
        assertEq(conduit.vow(), address(dss.vow));
        assertEq(address(mom.conduit()), inst.conduit);
        assertEq(mom.owner(), pauseProxy);
        assertEq(mom.authority(), address(0));
        // Nothing is wired into Core before the executive
        assertEq(dss.vat.wards(inst.conduit), 0);
        assertEq(conduit.wards(inst.mom), 0);
    }

    // --- Init ---

    function testInit() public {
        this._init(inst, _config());

        assertEq(dss.vat.wards(inst.conduit), 1);
        assertEq(conduit.wards(inst.mom), 1);
        assertEq(mom.authority(), chief);
        assertEq(conduit.delay(), DELAY);
        assertEq(conduit.window(), WINDOW);
        assertEq(conduit.approvers(approver), 1);
        assertEq(conduit.operators(operator), 1);
        assertEq(conduit.approvers(operator), 0);
        assertEq(conduit.operators(approver), 0);
        assertEq(dss.chainlog.getAddress(CONDUIT_KEY), inst.conduit);
        assertEq(dss.chainlog.getAddress(MOM_KEY), inst.mom);
    }

    function testInitReverts() public {
        SettlementConduitConfig memory cfg = _config();

        SettlementConduitInstance memory badVow =
            SettlementConduitDeploy.deploy(address(this), pauseProxy, usdsJoin, makeAddr("notTheVow"));
        vm.expectRevert("SettlementConduitInit/vow-mismatch");
        this._init(badVow, cfg);

        SettlementConduitInstance memory notHandedOver =
            SettlementConduitDeploy.deploy(address(this), address(this), usdsJoin, address(dss.vow));
        vm.expectRevert("SettlementConduitInit/pause-proxy-not-ward");
        this._init(notHandedOver, cfg);

        SettlementConduitInstance memory wrongMom = inst;
        wrongMom.mom = badVow.mom;
        vm.expectRevert("SettlementConduitInit/mom-conduit-mismatch");
        this._init(wrongMom, cfg);
    }

    function testInitRoute() public {
        this._init(inst, _config());
        this._initRoute(_sparkRoute());

        assertEq(conduit.routes(SPARK_ILK, SettlementConduit.Path.Draw), sparkVault);
        assertEq(conduit.routes(SPARK_ILK, SettlementConduit.Path.Pull), address(0));
        assertEq(conduit.routes(SPARK_ILK, SettlementConduit.Path.Send), sparkSubProxy);
        assertEq(conduit.cap(SPARK_ILK, SettlementConduit.Leg.PrimeToCore), CAP);
        assertEq(conduit.cap(SPARK_ILK, SettlementConduit.Leg.CoreToPrime), CAP);

        // A recipient without an allocator vault, such as a SubProxy that is only ever paid
        address keel = makeAddr("keelSubProxy");
        this._initRoute(
            SettlementConduitRouteConfig({
                ilk: "KEEL",
                vault: address(0),
                buffer: address(0),
                recipient: keel,
                capPrimeToCore: 0,
                capCoreToPrime: CAP
            })
        );
        assertEq(conduit.routes("KEEL", SettlementConduit.Path.Draw), address(0));
        assertEq(conduit.routes("KEEL", SettlementConduit.Path.Pull), address(0));
        assertEq(conduit.routes("KEEL", SettlementConduit.Path.Send), keel);

        // Both Prime-to-Core paths at once: the approver picks one per leg
        SettlementConduitRouteConfig memory both = _sparkRoute();
        both.buffer = sparkBuffer;
        this._initRoute(both);
        assertEq(conduit.routes(SPARK_ILK, SettlementConduit.Path.Draw), sparkVault);
        assertEq(conduit.routes(SPARK_ILK, SettlementConduit.Path.Pull), sparkBuffer);

        // Pre-funded only: the draw path is cleared
        this._initRoute(_sparkPreFundedRoute());
        assertEq(conduit.routes(SPARK_ILK, SettlementConduit.Path.Draw), address(0));
        assertEq(conduit.routes(SPARK_ILK, SettlementConduit.Path.Pull), sparkBuffer);
        assertEq(conduit.routes(SPARK_ILK, SettlementConduit.Path.Send), sparkSubProxy);
    }

    function testInitRouteReverts() public {
        this._init(inst, _config());
        SettlementConduitRouteConfig memory cfg = _sparkRoute();

        cfg.ilk = "ALLOCATOR-SPARK-B";
        vm.expectRevert("SettlementConduitInit/ilk-mismatch");
        this._initRoute(cfg);

        cfg = _sparkRoute();
        cfg.vault = dss.chainlog.getAddress("ALLOCATOR_BLOOM_A_VAULT"); // Grove's vault under Spark's ilk
        vm.expectRevert("SettlementConduitInit/ilk-mismatch");
        this._initRoute(cfg);

        // A pre-funded buffer must be the ilk's registered buffer
        cfg = _sparkPreFundedRoute();
        cfg.buffer = sparkSubProxy;
        vm.expectRevert("SettlementConduitInit/buffer-not-registered");
        this._initRoute(cfg);

        vm.expectRevert("SettlementConduitInit/empty-route");
        this._initRoute(
            SettlementConduitRouteConfig({
                ilk: "EMPTY",
                vault: address(0),
                buffer: address(0),
                recipient: address(0),
                capPrimeToCore: 0,
                capCoreToPrime: 0
            })
        );
    }

    // --- Prime side ---

    function testPrimeInit() public {
        _initSpark();

        assertTrue(_canDraw());
        // Draw only: no other vault function and no ward access, which `canCall` does not cover
        assertFalse(
            AllocatorRolesLike(roles).canCall(SPARK_ILK, inst.conduit, sparkVault, bytes4(keccak256("wipe(uint256)")))
        );
        assertEq(AllocatorVaultLike(sparkVault).wards(inst.conduit), 0);
        assertEq(usds.allowance(sparkBuffer, inst.conduit), type(uint256).max);
    }

    function testPrimeInitPreFunded() public {
        _initSparkPreFunded();

        // Only the allowance; the conduit cannot draw
        assertFalse(_canDraw());
        assertEq(AllocatorVaultLike(sparkVault).wards(inst.conduit), 0);
        assertEq(usds.allowance(sparkBuffer, inst.conduit), type(uint256).max);
    }

    function testPrimeInitReverts() public {
        this._init(inst, _config());
        SettlementConduitPrimeConfig memory cfg = _sparkPrimeConfig(sparkVault);

        // Core has not filed the route yet
        vm.expectRevert("SettlementConduitPrimeInit/draw-route-mismatch");
        this._primeInit(cfg);
        cfg.vault = address(0);
        vm.expectRevert("SettlementConduitPrimeInit/pull-route-mismatch");
        this._primeInit(cfg);

        this._initRoute(_sparkRoute());
        cfg = _sparkPrimeConfig(sparkVault);
        cfg.conduit = address(this);
        vm.expectRevert("SettlementConduitPrimeInit/conduit-mismatch");
        this._primeInit(cfg);

        cfg = _sparkPrimeConfig(sparkVault);
        cfg.buffer = sparkSubProxy;
        vm.expectRevert("SettlementConduitPrimeInit/buffer-mismatch");
        this._primeInit(cfg);

        cfg = _sparkPrimeConfig(dss.chainlog.getAddress("ALLOCATOR_BLOOM_A_VAULT"));
        vm.expectRevert("SettlementConduitPrimeInit/ilk-mismatch");
        this._primeInit(cfg);

        assertEq(usds.allowance(sparkBuffer, inst.conduit), 0);
        assertFalse(_canDraw());
    }

    function testPrimeRevoke() public {
        _initSpark();
        this._primeRevoke(_sparkPrimeConfig(sparkVault));

        assertFalse(_canDraw());
        assertEq(usds.allowance(sparkBuffer, inst.conduit), 0);
    }

    // --- Full settlements against production contracts ---

    function testSettlement() public {
        _initSpark();

        uint256 take = 1_000_000 * WAD;
        uint256 pay = 400_000 * WAD;

        vm.startPrank(approver);
        uint256 inflow = conduit.approve(SPARK_ILK, SettlementConduit.Path.Draw, take, "2026-11", 0);
        uint256 payout = conduit.approve(SPARK_ILK, SettlementConduit.Path.Send, pay, "2026-11", inflow);
        vm.stopPrank();

        vm.warp(block.timestamp + DELAY);
        // Settle the ilk's accrual first so that the deltas below are exactly the settlement amounts, then make
        // room for the debt increase as `draw` rounds it
        dss.jug.drip(SPARK_ILK);
        (, uint256 rate,,,) = dss.vat.ilks(SPARK_ILK);
        _ensureHeadroom(_divup(take * RAY, rate) * rate);
        (, uint256 artBefore) = dss.vat.urns(SPARK_ILK, sparkVault);
        uint256 daiVowBefore = dss.vat.dai(address(dss.vow));
        uint256 sinVowBefore = dss.vat.sin(address(dss.vow));
        uint256 bufferBefore = usds.balanceOf(sparkBuffer);
        uint256 subProxyBefore = usds.balanceOf(sparkSubProxy);
        uint256 supplyBefore = usds.totalSupply();

        // Draw: Spark's debt and Core's surplus rise by the amount, no USDS stays anywhere
        vm.prank(operator);
        conduit.exec(inflow);
        (, uint256 artAfter) = dss.vat.urns(SPARK_ILK, sparkVault);
        assertEq(artAfter - artBefore, _divup(take * RAY, rate), "debt");
        assertEq(dss.vat.dai(address(dss.vow)) - daiVowBefore, take * RAY, "surplus");
        assertEq(usds.balanceOf(sparkBuffer), bufferBefore, "buffer");
        assertEq(usds.balanceOf(inst.conduit), 0, "conduit usds");
        assertEq(dss.vat.dai(inst.conduit), 0, "conduit dai");
        assertEq(usds.totalSupply(), supplyBefore, "supply");

        // Send: booked as Vow sin, paid to the SubProxy as USDS, surplus untouched
        vm.prank(operator);
        conduit.exec(payout);
        assertEq(usds.balanceOf(sparkSubProxy) - subProxyBefore, pay, "payment");
        assertEq(dss.vat.sin(address(dss.vow)) - sinVowBefore, pay * RAY, "sin");
        assertEq(dss.vat.dai(address(dss.vow)) - daiVowBefore, take * RAY, "surplus after payout");
        assertEq(usds.totalSupply() - supplyBefore, pay, "supply after payout");
        assertEq(dss.vat.dai(inst.conduit), 0, "conduit dai after payout");
    }

    function testSettlementPreFunded() public {
        _initSparkPreFunded();

        uint256 take = 1_000_000 * WAD;
        vm.prank(approver);
        uint256 inflow = conduit.approve(SPARK_ILK, SettlementConduit.Path.Pull, take, "2026-11", 0);
        vm.warp(block.timestamp + DELAY);

        // Spark has not moved the amount into its buffer yet
        uint256 bufferBefore = usds.balanceOf(sparkBuffer);
        vm.prank(operator);
        vm.expectRevert();
        conduit.exec(inflow);

        // Spark's controller moves the amount into the buffer, under Spark's own limits
        deal(address(usds), sparkBuffer, bufferBefore + take);
        (, uint256 artBefore) = dss.vat.urns(SPARK_ILK, sparkVault);
        uint256 daiVowBefore = dss.vat.dai(address(dss.vow));
        uint256 supplyBefore = usds.totalSupply();

        // Pull: Core's surplus rises by the amount, Spark's debt is untouched and the USDS is burned
        vm.prank(operator);
        conduit.exec(inflow);
        (, uint256 artAfter) = dss.vat.urns(SPARK_ILK, sparkVault);
        assertEq(artAfter, artBefore, "debt");
        assertEq(dss.vat.dai(address(dss.vow)) - daiVowBefore, take * RAY, "surplus");
        assertEq(usds.balanceOf(sparkBuffer), bufferBefore, "buffer");
        assertEq(supplyBefore - usds.totalSupply(), take, "supply");
        assertEq(usds.balanceOf(inst.conduit), 0, "conduit usds");
        assertEq(dss.vat.dai(inst.conduit), 0, "conduit dai");
    }

    function testRouteMigration() public {
        // Spark moves from a drawn route to a pre-funded one
        _initSpark();
        vm.prank(approver);
        uint256 pending = conduit.approve(SPARK_ILK, SettlementConduit.Path.Draw, 1, "2026-11", 0);
        vm.warp(block.timestamp + DELAY);

        // Core files the new paths: the pending draw is no longer executable and is cancelled
        this._initRoute(_sparkPreFundedRoute());
        vm.prank(operator);
        vm.expectRevert("SettlementConduit/route-changed");
        conduit.exec(pending);
        vm.prank(approver);
        conduit.cancel(pending);

        // Spark revokes the obsolete draw role, which Core's change did not touch, and grants the allowance again
        assertTrue(_canDraw());
        this._primeRevoke(_sparkPrimeConfig(sparkVault));
        assertFalse(_canDraw());
        assertEq(usds.allowance(sparkBuffer, inst.conduit), 0);
        this._primeInit(_sparkPrimeConfig(address(0)));
        assertEq(usds.allowance(sparkBuffer, inst.conduit), type(uint256).max);

        // The freed reference is approved again on the new path
        uint256 take = 1_000_000 * WAD;
        vm.prank(approver);
        uint256 inflow = conduit.approve(SPARK_ILK, SettlementConduit.Path.Pull, take, "2026-11", 0);
        vm.warp(block.timestamp + DELAY);
        deal(address(usds), sparkBuffer, usds.balanceOf(sparkBuffer) + take);
        uint256 daiVowBefore = dss.vat.dai(address(dss.vow));
        vm.prank(operator);
        conduit.exec(inflow);
        assertEq(dss.vat.dai(address(dss.vow)) - daiVowBefore, take * RAY);
    }

    function testSettlementRecipientOnly() public {
        this._init(inst, _config());
        address keel = dss.chainlog.getAddress("KEEL_SUBPROXY");
        this._initRoute(
            SettlementConduitRouteConfig({
                ilk: "KEEL",
                vault: address(0),
                buffer: address(0),
                recipient: keel,
                capPrimeToCore: 0,
                capCoreToPrime: CAP
            })
        );

        uint256 pay = 77_284 * WAD;
        vm.prank(approver);
        uint256 id = conduit.approve("KEEL", SettlementConduit.Path.Send, pay, "2026-11", 0);
        vm.warp(block.timestamp + DELAY);
        uint256 before = usds.balanceOf(keel);
        vm.prank(operator);
        conduit.exec(id);
        assertEq(usds.balanceOf(keel) - before, pay);
    }

    // --- Mom ---

    function testMomStop() public {
        _initSpark();

        vm.expectRevert("SettlementConduitMom/not-authorized");
        mom.stop();

        vm.prank(ChiefLike(chief).hat());
        mom.stop();
        assertEq(conduit.stopped(), 1);

        vm.prank(approver);
        vm.expectRevert("SettlementConduit/stopped");
        conduit.approve(SPARK_ILK, SettlementConduit.Path.Draw, 1, "x", 0);

        // Restart is an executive action
        vm.prank(pauseProxy);
        conduit.file("stopped", 0);
        assertEq(conduit.stopped(), 0);
    }
}
