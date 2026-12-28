# MVP scope and decisions

Decisions taken by the project owner on 2026-10-02, with reasons.

## Architecture decision

- **Own MDX/XMLA engine in ABAP; SAP BW's native engine is not used.** The BW engine supports little of modern MDX
  and its lexer does not even parse some modern MDX, so patching in functions would not be enough. The ICF service
  `/sap/bw/xml/soap/xmla` exists on the system (answers 401) but is ruled out.
- BW is used as the **data source** (HANA-optimised InfoCubes, and aDSOs), not as the OLAP engine.

## Reference data

- **The FoodMart Sales cube `ZFMSALES` in BW is the main data source** (decision 2026-10-03). It is the target of the
  engine's tests and the first cube the model generator must handle; the demo cube `0D_NW_C01` is not a target. Details
  in `environment.md`.

## Target release (2026-10-04)

- **The ABAP code must run on SAP NetWeaver 7.50** (and later releases). The development system is ABAP Platform 2025,
  so activation there proves nothing about 7.50: `scripts/abaplint.sh` checks `src/` against the 7.50 syntax
  (`abaplint.json`). Not available in 7.50, for example: `RAISE EXCEPTION NEW` (7.52), `&&=` (7.54), `PCRE` (7.55),
  CDS view entities (`define view entity`, 7.55) and XCO; CDS views are DDIC-based (`define view` with
  `@AbapCatalog.sqlViewName`, at most 16 characters).

## Schema decision (2026-10-04)

- **The cube model is a Mondrian schema XML document**, stored as is and parsed by the engine into typed structures
  generated from Mondrian's meta-model `mondrian/mondrian/src/main/java/mondrian/olap/Mondrian.xml` (89 elements, 221
  attributes, including eMondrian's `DimensionAttribute`; `mondrian.xsd` is out of date and is not the reference). This
  replaces the model tables `ZZXXMLA1_CUBE/_DIM/_HIER/_LEVEL/_MEAS`. Parsing performance is dealt with only once it is
  shown to be a problem (then: cache the parsed schema). Stored, since 2026-10-05, as Mondrian stores it: a **file** of
  the server, named by a catalog of the data sources file `/WEB-INF/datasources.xml` (rows of table `ZZXXMLA1_FILE`,
  `docs/environment.md`, Catalogs), so a schema or a catalog is added without a new ABAP object. Until then a catalog
  was a generated class; the reason against a table, that the endpoint takes no uploads (it was anonymous then), holds still:
  the files are written by `scripts/sap-files.py` as a logged-on developer, never through the endpoint.
- Everything the meta-model allows is parsed; what the engine does not support is rejected when the schema loads, with
  an error, never silently ignored.
- **Comparable layouts only:** a schema is in scope if its tables have a layout a BW star schema can provide (fact
  table with SID foreign keys, SID/attribute tables of characteristics). The test is: the same schema in eMondrian
  (FoodMart tables) and in SAP (BW tables) gives the same answers on the same data.
- **No generation of BW objects from arbitrary schemas.** The use case is exposing an existing BW star schema within
  what Mondrian can express (so no key date / time-dependent attributes).
- **SQL dialect `hana`:** `<SQL>` in `<View>`/`<Table>` is chosen as Mondrian's `SqlQuery.CodeSet.chooseQuery` does, with
  `hana` as the engine's dialect and `generic` as the fallback. Mondrian has no HANA dialect, so eMondrian takes the
  `generic` (or `hsqldb`) variant of the same schema.
- **One schema, the same table names in both systems; no binding layer, no SQL in the schema.** The fact table is the
  BW table itself (`/BIC/F<cube>`); a dimension's table is a **generated CDS view per characteristic** (SID table
  joined with the active attributes; `ZZXXMLA1_CL_BW_VIEW_GEN`, see `bw-to-schema-mapping.md`). The views are
  DDIC-based CDS views (7.50 has no view entities); database view `ZZXXMLA1V` + 7 digits, the name the
  schema uses (decided 2026-10-04: always a number, 16 characters do not fit the prefix and a characteristic), DDL
  source `ZZXXMLA1_C` + the same digits (decided 2026-10-06: a namespace's slashes are not allowed in it). **NUMC columns are delivered as BW holds them**, each followed
  by its number `COLUMN_INT` (decided 2026-10-13, replacing "all NUMC columns as numbers" of 2026-10-04): BW's value
  (`0042`) is the default, a number as the member's key or name is a choice of the schema, which names the `_INT`
  column (the schema builder's "As numbers" per dimension; decided 2026-10-16 that it goes, NUMC being a string of
  fixed length, and the `_INT` columns stay for FoodMart's schemas: `next-steps.md`, Now: texts and captions). The reference's schema format names columns only, no
  expressions, and a view is shared by every schema of its characteristic, so the view has both. FoodMart's schemas
  name the numbers (`1997`, Store Sqft), the schema builder proposes BW's values. The eMondrian reference database holds copies of the BW tables and the same views, with
  HANA's view SQL (HSQLDB 2.3.2 accepts it and `/` in quoted names; checked 2026-10-04), so the data is identical.
- **The engine reads data with native HANA SQL through ADBC** (Mondrian's `SqlQuery` with a dialect), not with
  ABAP SQL: `<SQL>` variants are raw SQL embedded in the statement. Compile-time checks of table and column names are
  given up; correctness comes from integration tests that run the same way against SAP and eMondrian.

## Member decision (2026-10-12)

- **The target is BW on HANA, and a characteristic can have many millions of members.** The engine never reads a
  whole hierarchy or level into ABAP unless the query really asks for all of its members; whatever HANA can do on
  members is pushed down to it, as the facts are: the children of a member, a member by name or key, a member's
  parent, the members of a range, the number of children, and, under a non-empty evaluator, only the members with
  facts in the context and the subcube (one grouped query, not a filter of members already read).
- Members are read as the reference's `SqlMemberSource` reads them (by parent, by key, by name) and kept for the
  request in the schema reader's member cache (`MemberCache`); nothing is kept between requests yet (Session
  decision).
- Hierarchy order is the order of a member's keys from the first level (`RolapMemberBase.compareTo`, children by
  key), compared in ABAP, not a position in a list of all members.
- Deviation: `DrilldownLevel` and `DrilldownMember` under a non-empty evaluator read only the children with facts in
  the context, as `Children` does (`SqlContextConstraint`); the reference reads all children there. A NON EMPTY axis
  removes the others anyway, except where a calculated measure has a value without facts (which `Children` under a
  non-empty evaluator does not show in the reference either).
- Cell values are read only for the members asked for, in passes as the reference reads them (`CellRequest`,
  `FastBatchingCellReader`), never grouped over the whole fact table. As in the reference, a level column with more
  than `MaxConstraints` (1,000) keys is not constrained (`Aggregation.optimizePredicates`). Deviations: the reference
  also drops constraints by its bloat estimate (it needs column cardinalities), this is not ported; `Order`/`TopCount` do not sort in a pass that missed
  cells (its result is thrown away; the values are still asked for); a cell whose evaluation missed none is kept
  instead of being evaluated again in the next pass.

## Members with facts decision (2026-10-13)

- **A BW characteristic is shared by many providers**, and its master data (the SID table, the view) has many more
  values than one InfoCube or aDSO uses: customers, materials, cost centres of the whole company. Without NON EMPTY,
  MDX lists every member of a level, so Excel's filter lists and member browsers show all of them.
- The reference schema has nothing for this: a level's members are the rows of its dimension table. The views must
  stay as they are: they are shared by every provider of the characteristic (one view per basic characteristic) and
  joined in every fact query, which must stay a cheap 1:1 join (`bw-schema-design-guide.md`); a filter against the
  facts in the view would cost a fact scan per query and a view per provider.
- **Our extension, per dimension of a cube:** the annotation `olap4abap.membersWithFacts` (`true`) on a
  `DimensionUsage` (or on the `Dimension`; the usage's overrides it) makes the cube's members of that dimension only
  the rows of the dimension table whose key (the column the foreign key refers to) is in the fact table
  (`ZZXXMLA1_CL_SCHEMA=>c_members_with_facts`, `ZZXXMLA1_CL_MODEL=>member_table`): every member read (levels,
  children, by name, ranges, `Lag`/`Lead`, children counts, `LEVEL_CARDINALITY`, the operands of native
  `TopCount`/`Order`) reads from `( SELECT * FROM <view> WHERE <key> IN ( SELECT <foreign key> FROM <fact table> ) )`.
  Fact queries still join the view itself; the facts restrict it anyway. The reference ignores annotations, so the
  schema stays valid for it, but its answers differ: a member without facts is not a member at all (it cannot be
  named, `MDX object ... not found`), also where a calculated member would give it a value.
- The restriction is against all facts of the cube, not the query's context: a member with facts only in 2024 is a
  member in a query on 2025 (that is what NON EMPTY is for).
- **Time dimensions: to be decided later.** A period without facts (a month without sales, a future month) should
  probably stay a member: `ParallelPeriod`, `Lag`, `PeriodsToDate` and ranges count positions along a level, and a
  gap changes their answers. Until then the annotation is refused on a `TimeDimension`; the aDSO's calendar
  dimensions (standard dimensions over `0CALYEAR`, ...) are not annotated in the clinic demo either.
- Tested on the clinic demo (`clinic-demo.md`, `scripts/clinic_test.py`), whose patients include 300 registered
  without a visit; FoodMart (`ZFMSALES`) stays without the annotation, so the reference's answers still apply.
- The schema generator proposes the annotation on every dimension of the cube (on by default, 2026-10-13); the UI
  switches it per dimension in the cube pane and removes it from a dimension marked as time.
- Open: HANA's plan for the semi-join on a large provider (a fact scan per member read, kept for the request by the member cache) not measured.

## Empty cells decision (2026-10-14)

- **The reference writes every empty cell** of an Execute answer whose cell properties include one an empty cell has
  (`FORMAT_STRING`, `FONT_FLAGS`, which Excel always asks for; `XmlaHandler.emitCell` leaves out only a cell without
  any). An Excel grid of two large levels with few facts is then almost only empty cells: on the wide demo 1,002,001
  cells of which 11,945 have a value, 137 MB, which also comes close to the memory of the work process.
- **Our extension, per cube:** the annotation `olap4abap.omitEmptyCells` (`true`) on the `Cube`
  (`ZZXXMLA1_CL_SCHEMA=>c_omit_empty_cells`) leaves the empty cells out of `CellData`, but the first (ordinal 0), as
  the reference keeps the first; a client takes a missing ordinal as an empty cell (as from SSAS, which writes no empty
  cells). Default false: the reference's answer, which the tests compare with. The same grid is then 3 MB.
- The schema generator proposes the annotation on every cube (on by default, 2026-10-14); the cube's pane in the UI
  switches it ("Omit empty cells"). FoodMart's reference schemas stay without it.

## Discover cache decision (2026-10-14)

- **Discover answers are kept** for 12 hours (`ZZXXMLA1_CL_DISCOVER_CACHE=>c_valid_hours`) in table
  `ZZXXMLA1_DSCACHE`, gzipped, keyed by the SHA-1 of the request's text (`ZZXXMLA1_CL_XMLA_HANDLER=>discover_key`:
  request type, URL, restrictions, properties; the text is kept and compared too). A hit is answered before the
  repository and the schemas are read; the session header is added to it as to any answer. Faults are not kept.
  The reference keeps its schemas in memory, not its answers; this is our extension.
- **Invalidation:** every write or delete of a server file (`ZZXXMLA1_CL_FILES`: accept, remove, `sap-files.py`,
  setup) and the time master data fill clear the table in their LUW; an answer started before a file changed is not
  kept (`ZZXXMLA1_FILE-CHANGED_AT`). Its own table, not the file store: the cache is data, not a file of the server.
- **Not in the MVP:** BW-specific checks of master data and facts (a characteristic's master data activated, a request
  loaded); until then members and cardinalities changed in BW are seen after 12 hours at most.

## Catalog decision (2026-10-06, may be revisited)

- Mondrian's levels are **data source → catalog → schema → cube**: `/WEB-INF/datasources.xml` lists data sources, each
  with catalogs; a catalog's `<Definition>` is one schema file (catalog and schema are 1:1, XMLA still shows both as
  `CATALOG_NAME` and `SCHEMA_NAME`), and the schema defines the cubes. A cube object belongs to exactly one catalog, but
  Mondrian lets the same cube name (or the same schema file) appear in several catalogs as independent cubes.
- **For the MVP each cube is served from its own catalog**: the schema generator proposes one schema with one cube
  per provider, accepted as one catalog. A server is hardly going to have more than one or a few cubes, so several
  cubes per catalog and moving a cube between catalogs are not supported in the UI (the XML tab can still put more
  cubes into one schema). A cube "moves" by removing its catalog and accepting the schema again under another name.
- Stricter than Mondrian: cube names are unique across all catalogs of the server (`ZZXXMLA1_CL_SCHEMA`,
  "Cube '...' is defined twice"), so two catalogs cannot have a cube of the same name, nor name the same schema file.
- Catalogs can be removed (`schema-generator.md`, Removing).
- **Revisit** when a server needs several cubes in one catalog or the same cube name in two catalogs: then cubes are
  keyed by catalog and name in `ZZXXMLA1_CL_SCHEMA` and everything that looks a cube up by its name only, and the UI
  gets "add to catalog X" next to a new catalog for a proposal.

## Session decision (2026-10-05, may be revisited)

- **XMLA sessions are stateless**: the server stores nothing per session. `BeginSession` gets a new id (a GUID),
  `Session` and `EndSession` get the client's id back unchecked, and an Execute without statement (Excel opens its
  session so) gets an empty answer. Reason: the server only reads, and what Mondrian keeps per session is credentials
  (out of scope) and session-scoped `CREATE MEMBER`/`CREATE SET`, which Excel does not need (its calculated measures
  and named sets arrive as `WITH` in each query). Clients only need the protocol: the `Session` header in the answer.
- Differences from Mondrian that follow: an id the server never gave or one already ended is accepted (Mondrian
  faults: "Session with id ... does not exist"); there is no idle timeout; `DISCOVER_SESSIONS` lists nothing.
- **Revisit** when a client needs state across requests: `CREATE MEMBER`/`CREATE SET`/`DROP` (session calculations,
  `mondrian.xmla.XmlaHandler` `CalculatedFormula`), per-session properties such as a catalog or locale chosen once, or
  a reason to cache per session (members, results). Then: a session store keyed by the id (a table or shared memory,
  since every HTTP request may reach another work process), with Mondrian's checks and an idle timeout
  (`mondrian.server.Session`, `IdleOrphanSessionTimeout`). The code to change is
  `ZZXXMLA1_CL_XMLA_REQUEST=>CHECK_HEADER` and `ZZXXMLA1_CL_XMLA_HANDLER->WITH_SESSION`.

## BW MDX decision (2026-10-25)

- **BW's own MDX on InfoProviders is in scope** (decided with the user): a client written for BW's XMLA service
  (`/sap/bw/xml/soap/xmla`, catalog and cube `$<InfoProvider>`) gets BW's answer from a separate endpoint of
  olap4abap: the statements as BW accepts them (`FROM [$ZCLVISITA]`, `[ZCLDOC   ZCLDOC_ORG   001]`, `LEVEL01`,
  `[CARD   0HIER_NODE   ]`), BW's names in the answer and the rowsets, BW's values, and the analysis authorisations
  as BW checks them. olap4abap's engine runs them, BW's engine stays unused (Architecture decision): it is a naming of
  the same model and engine, not a second engine or a second schema (`next-steps.md`, Next: BW's MDX on InfoProviders).
  The first goal is narrower: BW's statements on a separate endpoint of ours (`/zzxxmla1/bw`) with the user and key
  date as parameters, answered with the authorisation result only, never data (so the user need not log on),
  compared with BW's per test user and key date, and the check's SQL statements in the trace.
- **Out of scope:** MDX on BEx queries (cube `[<InfoProvider>/<query>]`: structures, restricted and calculated key
  figures, query filters and defaults; too much re-engineering), `SAP VARIABLES` and BW's variable rowsets, and
  providers without an accepted catalog of olap4abap (the naming needs the generated views).
- **The engine stays a superset:** a statement in BW's names may use every function the engine knows; BW's refusals
  of modern MDX are not imitated.

## In scope (MVP)

- Cubes over HANA-optimised InfoCubes / aDSOs (see `bw-to-schema-mapping.md`).
- **Only SUM key figures**: `RSDKYF` standard aggregation (`AGGRGEN`) = SUM, exception aggregation (`AGGREXC`) = SUM,
  and not non-cumulative (`NCUMFL` initial). On the dev system this is 135 of 181 key figures; all 3 key figures of
  `ZFMSALES` (and all 6 of the demo cube `0D_NW_C01`) qualify.
- **Time-independent, flat attributes.**
- **Mondrian level-based hierarchies built over flat attribute columns** (for example Year > Quarter > Month from flat
  time characteristics, Country > State > City from flat navigational attributes). They need only schema XML and
  engine support, nothing from BW's hierarchy tables.

## Authorisation decision (2026-10-22)

- **BW analysis authorisations are in scope** (decided with the user; until then out of scope, since reading the BW
  tables directly bypasses them). They are enforced as the probe `ZZXXMLA1_BW_AUTH_PROBE`
  (`ZZXXMLA1_CL_BW_AUTH_PROBE`, `clinic-demo.md`, Probing BW's authorizations on them) defines them:
  - **Flat values** (`RSECVAL_STRING`: characteristic, sign, option, low, high), the aggregation authorisation `:`
    included.
  - **Hierarchy values** (`RSECHIE_STRING`). BW defines a hierarchy authorisation by hierarchy name and version
    (`TCTHIENM`, `TCTHIEVERS`) and by node name and node type (`TCTNODE`, `TCTNIOBJNM`: `0HIER_NODE` for a text node,
    else the characteristic or an external one), not by `HIEID`. A line applies to the hierarchy olap4abap serves
    under that name and version (`<name>_<version>` of a version-dependent one).
  - **Key date:** a line of validity 1 (`TCTACOMPM`, "Name and Version Identical") applies to the hierarchy of its
    name and version whatever its date (`TCTHIEDATE`), and the nodes it shows are those of the hierarchy's slice
    valid at the key date. The check takes the key date as a parameter: queries use 9999-12-31, the key date
    olap4abap works with (hierarchies, attributes and texts, see Key-date logic below), and the tests run it at
    several key dates, so that it agrees with BW for every slice of a time-dependent hierarchy, not only the one
    queries see now. That queries see the slice valid to 9999-12-31, not today's, gives no number BW would not give
    (decided with the user 2026-11-19): a user of BW's MDX can set the key date (the probe does, `RRT_SET_KEY_DATE`),
    so BW's answer at 9999-12-31 is one the user can get from BW. A slice starting in the future (a node's subtree
    larger than today) needs no guard.
  - **Validity 0 and 1 are supported, 2 and 3 are not** (decided with the user 2026-11-13). Validity 0 ("Name,
    Version Identical and Key Date Less Than or Equal to") is validity 1 up to the line's date; after it the line
    still authorizes its flat values but shows no node of its hierarchy, which BW then does not list (HVAL0). A user
    with an authorisation with a line of validity 2 ("Name Identical", any version) or 3 ("All Hierarchies") that
    applies to the query's provider is not authorised, as with a variable: the query is a fault (reason `VALIDITY`),
    whatever else the user has. The comparisons count HVAL2 and HVAL3 apart as out of scope.
  - **Variables are not supported** (decided with the user 2026-10-23): olap4abap does not fill them (`$` values,
    filled by a customer exit at query time). A user with an authorisation with a variable that applies to the
    query's provider is not authorised: the query is a fault (no authorisation), whatever else the user has.
    Narrowed with the user 2026-12-28: a variable counts only on an authorisation-relevant characteristic of the
    provider, so one on a characteristic the provider does not have refuses nothing. It still counts on `0TCAKYFNM`
    and on any navigation attribute until their own refusals (below) are built. A variable on `0TCAIPROV`,
    `0TCAACTVT` or `0TCAVALID` counts too, unless the fixed values of these rule the authorisation out.
  - **At most 63 relevant authorisations per user and provider** (decided with the user 2026-11-12): the check of a
    cartesian product numbers the user's authorisations and keeps per requested member a bit mask of those that
    admit it in one `BIGINT` (`next-steps.md`, The check for other callers). Only the authorisations relevant to the
    query's provider count: those that apply to it (`0TCAIPROV`, `0TCAACTVT`, `0TCAVALID` admit the provider,
    display and today; one without a line for an authorisation-relevant characteristic of the provider applies and
    allows nothing of it, BW's Rules below);
    authorisations for other providers are left out before the numbering. A user with more than 63 relevant
    authorisations is not supported: every query on that provider is a fault (an `ERROR` of the ABAP API), raised
    when the profile is read.
  - **Key figure authorisations are not supported** (decided with the user 2026-11-19): a user whose profile
    restricts key figures on the query's provider is not supported: every query on that provider is a fault (an
    `ERROR` of the ABAP API, reason `KEY_FIGURES`), raised when the profile is read, whatever else the user has.
    The profile restricts key figures when `0TCAKYFNM` is authorisation-relevant (`RSDCHA-AUTHRELFL`) and an
    applying authorisation has no line on it or a line other than `I EQ *`; a line on it while it is not
    authorisation-relevant is ignored, as BW ignores it. So olap4abap never shows a key figure BW would withhold,
    whether it refuses (today's check) or withholds cells (planned).
  - **Authorisation-relevant navigation attributes are not supported** (decided with the user 2026-11-19), as key
    figure authorisations: a user whose profile restricts a navigation attribute the query's provider has switched on
    is not supported: every query on that provider is a fault (an `ERROR` of the ABAP API, reason
    `NAVIGATION_ATTRIBUTE`), raised when the profile is read, whether or not the query uses the attribute. The
    profile restricts it when the attribute is authorisation-relevant (BW's flag of the navigation attribute, its own
    authorisation name `<characteristic>__<attribute>`) and an applying authorisation has no line on it or a line
    other than `I EQ *`. Why not more: the attribute's value comes from master data (time-dependent at the key date),
    not from the facts, and BW is understood to check it only when the query uses it; neither is probed yet, and a
    check that ignored it could show what BW withholds.
- **Identity is not olap4abap's:** the user is managed on the SICF node; olap4abap takes `sy-uname` as given and
  checks the authorisations of that user. It reads the user with BW's released `RSEC_GET_USERNAME` (the user of
  `sy-uname`, or under BW's "Execute as Other User" the user being tested, as BW's own checks do), so that a check run
  as another user, as the probe runs, checks that user.

### BW's rules (observed 2026-10-24, step 2)

What BW's MDX does with the scenarios of `clinic-demo.md` (Authorization scenarios), recorded per test user and key
date in `reference/auth/` (`scripts/auth_probe.py`, BW's "Execute as Other User", relied on as BW documents it, not
checked against a logon since 2026-11-16, decided by the user; the first recording, 2026-10-24, checked each
statement of 9999-12-31 logged on as the user, whose answer is kept and wins where they differ). These are the rules olap4abap follows (`next-steps.md`, steps 3 to 5). A
selection BW does not allow is refused or unknown, never filtered silently; where BW filters, it says so below.

- **Refusals are of three kinds**, kept apart by the check: a value the user has no authorisation for at all does
  not exist for the user (a slicer on it is BW's "Value 002 for characteristic ZCLDOC unknown"); a selection of
  values the user may see that the user may not see together, or aggregated, is "You do not have sufficient
  authorization" (EYE 007); a hierarchy or node outside the user's hierarchy authorisations is "No authority for the
  node from characteristic ZCLDOC, hierarchy ZCLDOC_ORG (...)". A user with no authorisation on the provider is "You
  do not have sufficient authorization for the InfoProvider ZCLVISITA" on every query.
- **The selection of an MDX statement is the product of its members per characteristic, not the tuples it shows**
  (observed 2026-11-16, CROSS: `ZCLA_X1` 009 with I10, `ZCLA_X2` 012 with J45). On the InfoProvider, rows of exactly
  the two allowed pairs, `{([ZCLDOC].[009], [ZCLDIAG].[I10]), ([ZCLDOC].[012], [ZCLDIAG].[J45])}`, are refused
  ("cells: EYE 007"): the axes are built, the read of the cells selects `{009, 012} x {I10, J45}`, and `(009, J45)`
  is in no authorisation. One pair as rows and slicer is allowed. SAP documents the rule for a selection: "a query
  selection accesses the cartesian product of the filters on the individual characteristics", and "the combination
  of two or more analysis authorizations is not necessarily rectangular" (SAP Learning, Implementing Authorizations
  in SAP BW/4HANA, Using Variables in Authorizations); a selection that is not a subset of the authorizations shows
  nothing, "even if part of the selection is a subset" (Explaining Analysis Authorizations). A BEx query is several
  selections: query `TEST1` on `ZCLVISITA` with a row structure of the elements (012, J45) and (009, I10) is allowed
  for the same user, also through MDX on the query (`[ZCLVISITA/TEST1]`), each element a rectangle within one
  authorisation; MDX on the InfoProvider makes one selection of an axis's tuples.
  **Scope (decided by the user 2026-11-16):** olap4abap checks as BW's MDX on InfoProviders does: the combinations
  in the query are ignored (those in the authorisations are not), one member list per authorisation-relevant
  characteristic (a characteristic the query does not name: its aggregate), and their cartesian product must be
  authorised. The check up to then took an axis's tuples as they are and allowed the CROSS rows BW refuses. Out of
  scope, later: an option that checks as a BEx query does, each tuple of an axis its own selection (Out of scope
  below).
- **Aggregation needs `:`.** A query that does not name an authorisation-relevant characteristic (the total, a slicer
  on the other characteristic only) aggregates it and is refused without `:` on it (EQ: total refused; EQ_AGG:
  allowed). The aggregate is over all values, not over the visible ones (the total is 33,956 for every user with
  `:`, as for FULL). `:` alone (AGG) allows the aggregate and no value: every value is refused ("You do not have
  analysis authorization for any char. values of char. ZCLDOC").
- **Flat members are refused, not filtered.** `[ZCLDOC].Members` (with or without NON EMPTY) is refused for every
  user who may not see every value, `:` or not; it is answered only with `*` (FULL). So are crossjoins with it. The
  values a user may see (EQ, BT, CP, a hierarchy line's leaves) work as slicer, each alone. The flat hierarchy holds
  the not-assigned value too (`000`, `#`, shown last), so H3, which has every leaf, is refused `LEVEL01` of it.
- **`CP` on a NUMC characteristic** also takes the pattern's leading digits as a number of the key's length: `01*`
  admits `001` as well as `010`-`019` (CP).
- **`#`** authorises the not-assigned value only: NA sees no physician; NA_AGG has the aggregate. (The probe asks
  no slicer on `#` itself: every visit has a physician.)
- **Hierarchy lines give flat values** too: the leaves the node covers in the slice valid at the line's date
  (`TCTHIEDATE`, 9999-12-31 for every scenario), whatever the key date (H1: `001`-`005` and `008`, also in 2024 when
  `008` is not below GP in the slice the query shows; HV2, version `002`: `001`-`005`; H3: all; HLEAF: `008`). Today's
  slice or the line's date: the scenarios cannot tell them apart (step 4 takes the line's date); type 0 (H0) and type 2
  (H2, to a level above the leaves) give no leaf, so no value. Several lines of one authorisation add up (2HIE: the
  leaves of `CARD` and of `RIVER`).
- **A leaf in the hierarchy is a node of the key date's slice, not a value** (decided 2026-11-12, H2LEAF and
  HDATE): a leaf the query names or shows in a hierarchy is allowed where a line shows it in the slice of the key
  date, at its own depth, whether or not it is a flat value of the line (HDATE at 9999-12-31: `008` is below `GP`
  there, but no value of the line's slice to 2024-12-31; BW allows it alone and in every set). Under a type 0 or 2
  line BW refuses some sets of such leaves and expansions that end on leaves; olap4abap does not
  (`known-issues.md`, BW's unexpected answers).
- **A hierarchy is restricted, not refused, where the user has a line on it**: its members are the authorised
  subtree only, re-rooted (H1: `[ZCLDOC_ORG 001].Members` is GP and its six physicians, `LEVEL00` is GP, `LEVEL01` the
  physicians; GP has no parent: `.Parent` is empty), its ancestors refused as slicer or on rows, a visible node's
  value the full aggregate of its subtree (H2's SPECIAL 10,044 as for FULL). A node the user may see but not expand
  (type 0, or at the level limit of type 2) has no children (`.Children` empty) and makes `.Members` of the hierarchy
  refused (H0, H2), while `Level.Members` answers the visible nodes of the level. Node type 1 has every member of
  the subtree; type 3 shows the complete hierarchy as it is, its node of the values not assigned (`REST_H`) with
  them (`000`) too (H3). BW's metadata lists the hierarchies a user has a line on whose node is in the key date's
  slice (HNEW: a node of the 2025 slice only lists nothing in 2024; and every hierarchy of a characteristic with
  `*`); a hierarchy without such a line is refused as a whole (members, nodes, crossjoins), only `Level.Members` of
  it answers, empty.
- **An authorisation without a line for an authorisation-relevant characteristic applies and allows nothing of
  it** (MISS: `ZCLDOC` `EQ 001` and no line on `ZCLDIAG`): BW knows `001` (a slicer on it is refused at the cells,
  EYE 007), the other physicians are unknown, every diagnosis and node is refused and no hierarchy is listed.
- **Within one authorisation the characteristics combine as AND, several authorisations as OR** (a union of
  sub-cubes, not per characteristic): CROSS (`009` with `I10`, `012` with `J45`) answers `(009, I10)` and
  `(012, J45)` and refuses `(009, J45)` and `(012, I10)` (EYE 007), each value alone (it aggregates the other) too;
  COMB answers PULM's subtree with a slicer in RESPIRATORY and refuses the rest.
- **Key date:** BW shows a hierarchy in its slice valid at the key date, and a line's nodes there: the slices of
  `ZCLDOC` make the members differ by key date (H1's GP without `008` in 2024, where `008` is refused as a node of
  `ZCLDOC_ORG 001`). The flat values of a line do not follow the key date (above: `008` is a value of H1 in 2024).
- **Drill-through** cannot be probed: BW's MDX has no `DRILLTHROUGH`. olap4abap checks the cell's selection, as for
  a slicer.
- **Empty against refused:** BW answers EMPTY only where the selection is allowed and has no members (children of a
  node that may not be expanded, the parent of the top node, a level with no visible member); every other selection
  outside the region is refused (above).

## Out of scope (MVP)

- **BW external hierarchies with a time-dependent structure** (nodes with validity, `RSDCHABAS-HIENDTFL`), and
  the slices of an entirely time-dependent hierarchy other than the one valid to 9999-12-31. Time-independent ones
  are in scope since 2026-10-15 (decided with the user; `next-steps.md`, Then: time-independent BW hierarchies), as
  Mondrian **parent-child hierarchies** over a materialized closure, also with nodes under several parents. Since
  2026-10-17 (decided with the user) version-dependent and entirely time-dependent ones are too, as the texts are:
  each version is a hierarchy of its own, named `<name>_<version>` (`ZCLDOC_ORG_001`, annotations
  `olap4abap.bwHierarchy` and `olap4abap.bwHierarchyVersion`), served at its slice valid to 9999-12-31 (no key date).
  Sign reversal of hierarchy nodes is out of scope.
- **Key-date logic** other than the key date 9999-12-31 olap4abap works with (see
  `mondrian-hierarchies-and-time-dependency.md` for how it could be added later: a key-date view per characteristic). Time-dependent attributes and texts are read as one snapshot, valid on 9999-12-31
  (`bw-schema-design-guide.md`, decided 2026-10-08), as BW shows them with that key date.
- Key figures with MIN/MAX, exception aggregation (AV0/AV1/LAS) or non-cumulative behaviour; mixed
  currency/unit handling (the demo cube has a single currency and unit); the package dimension and other technical
  characteristics; Composite/MultiProviders; non-HANA cubes (F+E table union); aggregate tables, roles, virtual
  cubes, ragged hierarchies. (Drillthrough was out of scope too, but Excel offers it on every cell, so it is done:
  `DRILLTHROUGH`, with the cube's default `DrillThroughAction` when there is no `RETURN`.)
- **Authorisation as a BEx query checks it** (decided with the user 2026-11-16, later): an option under which the
  tuples on an axis are respected, each tuple (with the slicer, the subselects and the aggregates of the
  characteristics it does not name) its own selection, as each element of a BEx query's structure is; it allows
  queries BW's MDX on InfoProviders refuses (CROSS's two pairs as tuples). In scope is the product per
  characteristic (BW's rules above).

## Open points

- SID 0 ("not assigned", the initial key): it is a member like any other, the empty member. FoodMart data was extended
  so that every dimension has one (id 0, see `environment.md`), and BW SIDs equal the FoodMart ids, id 0 being SID 0.
  Member counts include it. A cube whose facts never use SID 0 would still list it as long as the master data has the
  record; a rule "only if facts use it" is not implemented.
- Text language handling (demo characteristic is language independent, others are not).
