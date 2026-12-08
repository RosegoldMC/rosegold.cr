# Auditing a Minecraft update

Run the offline audit before changing protocol mappings. It compares observations from 2 vanilla generated report directories, with explicit version labels. An empty diff does not establish compatibility: packet bodies can change without changing a packet's name or ID.

## Generate the inputs

Use the extraction pipeline in the [minecraft-data shard](https://github.com/rosegoldmc/minecraft-data.cr), pinned by this repository's `shard.yml`. The audit does not download or execute jars.

At shard commit `e4fda1fb3edd7c3f416aefe64972d4eebb7664f3`, run `tools/scripts/extract.sh <version> <work_dir>` with a fresh, empty, absolute work directory for each version. The extractor needs Java matching each Minecraft version, plus curl, git, jq and unzip; see the shard's README for current prerequisites. It downloads jars, runs vanilla `--reports`, and extracts additional inputs for the shard generator.

The `tools/justfile` recipe always uses `tools/work/`. Move that entire directory out of the way before extracting a different version. Copying only `reports/` leaves cached jars behind, and the next extraction would reuse them.

The audit consumes only each work directory's `reports/`:

```text
reports/
  packets.json
  registries.json
  blocks.json
  minecraft/components/item/**/*.json
```

These are raw vanilla reports, not the shard's transformed `data/<version>/` files. Keep the extraction version metadata and download checksums alongside the work directories. Version labels passed to the audit are caller assertions, not facts recovered from the reports.

## Run the audit

From the Rosegold repository, replacing the paths and labels with the actual extracted versions:

```sh
crystal run script/version_audit.cr -- \
  --from-version 26.3 --to-version 26.4 \
  /path/to/baseline/reports /path/to/target/reports > audit.md

crystal run script/version_audit.cr -- \
  --from-version 26.3 --to-version 26.4 --format json \
  /path/to/baseline/reports /path/to/target/reports > audit.json
```

The labels above demonstrate the command, not an assertion that those inputs have been extracted or audited. The command reads the supplied paths and writes only to stdout. Shell redirection creates the output files. It does not modify Rosegold, its data shard, or support declarations, and does not make network requests or launch subprocesses.

Exit status `0` means the comparison completed, including when differences exist. Status `1` means argument or input validation failed; diagnostics go to stderr and no success report is emitted. A missing required file, missing or empty item-report tree, wrong field type, duplicate scoped ID, incomplete block states, or inconsistent registry references fails the audit. Only the documented report schema is supported; a future schema change needs an explicit parser update.

## Read the results

The JSON output has `schema_version: 1`, `compatibility: "unverified"`, before/after labels and per-file SHA-256 hashes, sorted `changes`, `warnings`, and `manual_tasks`. Each change has a domain, semantic key, change kind (`added`, `removed`, or `changed`), and before/after values. No timestamps or absolute input paths enter the output. Identical inputs and labels produce identical output.

Domains cover:

- `packets`: state, direction and namespaced packet name, with reported numeric IDs. An ID reused by a different name produces removal and addition, not an inferred rename.
- `registries` and `registry_entries`: registry metadata/defaults and namespaced entry IDs. IDs are scoped to their registry.
- `blocks` and `block_states`: declared property values and states matched by their property maps, including IDs and the default-state marker. State-array ordering is ignored; declared value arrays retain their order.
- `item_defaults`: the reported component object for each registered vanilla item, or `not_reported` with unknown components. Nested objects compare without regard to key order; arrays retain their order.

Vanilla's component provider skips empty component sets. Consequently an absent individual item file cannot be distinguished from a truncated extraction. The audit retains that uncertainty rather than treating absence as an empty component map. A missing entire tree fails validation. The initial tool accepts the vanilla `minecraft` item namespace only. It does not compare default components belonging to other registries.

File hashes identify the consumed bytes. They neither authenticate the source nor prove that the version labels are correct. Reformatting an input can change its hash while leaving the semantic diff empty.

The report always leaves packet/component binary layouts and registry payload schemas unverified. It also cannot verify entity metadata, interaction behavior, hardness, collision, or block outlines. Unchanged names, IDs, and defaults do not rule out changes in any of these.

## Finish the version update

Use the report to organize the remaining work:

1. Check affected packet bodies and component stream codecs against target-version decompiled source. Check unchanged IDs too. Review `src/rosegold/packets/`, `src/rosegold/packets/protocol_mapping.cr`, and component mappings/readers in `src/rosegold/inventory/slot.cr`. Packet ID changes still require explicit approval.
2. Update the minecraft-data shard through its extraction, transformation and validation workflow. Review carried-forward runtime values and version deltas. Generate block outlines separately, then pin the reviewed shard commit in Rosegold. This audit does not regenerate assets.
3. Review entity metadata and interaction behavior against target-version source. Add focused packet/component and behavior regressions where needed. RawPacket fallback or a successful login is insufficient evidence of compatibility.
4. Coordinate `src/rosegold/versions.cr`, exact-version entrypoints, README claims, and `.github/workflows/ci.yml` with slim-build coverage. Do not promote support based on this audit alone.
5. Run focused offline specs and the affected exact-version slim builds. Then run the live integration version matrix from CI against the corresponding servers. Offline checks, compilation, CI, and live behavior are separate evidence.

## Check packet mappings

The packet tool loads the same packet classes as the default build. It reads vanilla `packets.json` offline and never edits mappings:

```sh
crystal run script/packet_ids.cr -- \
  --from-protocol 777 --from-reports /path/to/26.3/reports \
  --to-protocol 778 --to-reports /path/to/26.4/reports

crystal run script/packet_ids.cr -- \
  --check 777 --reports /path/to/26.3/reports \
  --check 778 --reports /path/to/26.4/reports
```

Proposals match resource names within the same state and direction. Review the unmatched names, new unimplemented packets, and classes missing a baseline mapping. A failed proposal emits no partial output. The check exits nonzero for absent IDs or unreviewed name changes between supplied protocols. When a class maps one supplied protocol but omits another, the check follows its scoped resource name into the other report: an existing packet fails as `MISSING`; an absent packet gets a version-only note. Classes with no mapping in any supplied protocol are listed as `Not covered`, since these reports cannot establish their resource names. Its class-specific rename table applies the 26.4 login renames on the correct side of protocol 778, including these coverage checks. It also checks the spectate forwarding table, shared by the raw relay. That table (`Spectate::Server::UNIMPLEMENTED_FORWARDED`) holds one block per protocol, keyed by vanilla resource name; a new protocol gets a new block built from the proposal's `spectate/<name>` lines, and earlier blocks stay untouched. A protocol whose IDs match an earlier one reuses its block. A single report cannot detect two classes swapped onto valid IDs; supply both versions. These checks do not verify packet bodies, and packet ID changes still need approval.

Check the runtime data component tables against vanilla `registries.json` separately:

```sh
crystal run script/packet_ids.cr -- --registries \
  --check 777 --reports /path/to/26.3/reports \
  --check 778 --reports /path/to/26.4/reports
```

`--registries` replaces the packet check and requires check mode. It compares every ID and namespaced name in `DataComponentTypes::PROTOCOL_MAP` with `minecraft:data_component_type`, failing on missing, extra or swapped entries. It does not check component payload codecs or menu IDs, and never edits the tables.

`spec/tooling/version_claims_spec.cr` keeps enabled versions, exact-version entrypoints, CI coverage and README claims together, and checks the latest-stable default.

## Promote a prerelease

1. Extract fresh reports for the release and compare them with the supported prerelease. Confirm its protocol number and review changed codecs and gameplay against release source even when reports match.
2. Promote the minecraft-data directory and regenerate its version metadata. Replace the prerelease protocol key and version label in Rosegold, rename its entrypoint and specs, and update CI, README and the test server default. Keep the generic prerelease fallback logic.
3. Turn prerelease-only behavior gates into release thresholds where later protocols inherit the format. Recheck exact protocol tables and cryptographic vectors, whose inputs include the protocol number. Remove prerelease-specific support claims.
4. Run the packet check with both versions' reports, version consistency specs and the normal offline/slim checks. Run the release's live integration matrix separately in CI.

## Tool verification

The audit specs do not load Rosegold or connect to a server:

```sh
crystal spec spec/tooling/version_audit_spec.cr
crystal tool format --check script/version_audit.cr script/version_audit spec/tooling/version_audit_spec.cr
```

Report shapes were checked against `PacketReport`, `RegistryDumpReport`, `BlockListReport`, `RegistryComponentsReport`, and `PackOutput` in the [26.3 decompiled source](https://github.com/extremeheat/extracted_minecraft_data/tree/7c0695f918f2b96b09b66169ba54b7aa6e85244f). The upstream shard extractor remains the source of truth for generating the inputs.
