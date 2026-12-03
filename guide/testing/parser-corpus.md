# Parser regression corpus

The normal spec suite includes a small, deterministic parser corpus. These tests call known readers directly, so a failed parse cannot disappear into the client's `RawPacket` fallback. They do not need a Minecraft server.

## Generated particle contract

[`particle_spec.cr`](../../spec/models/particle_spec.cr) reads the particle registry for every `Client::SUPPORTED_PROTOCOLS` entry. The registry comes from `lib/minecraft-data/data/<version>/particles.json` at the revision in `shard.lock`.

The contract is schema 1, with `particles` and `position_sources` arrays whose entries contain `{id, name, codec}`. IDs must match their array indices. The pinned shard's generator derives registration order and codec names from Mojang-mapped `ParticleTypes.java` and `PositionSourceType.java`, then checks registry IDs and names against vanilla `reports/registries.json`. See the shard's [input provenance](https://github.com/rosegoldmc/minecraft-data.cr#what-each-input-gives) and `tools/scripts/lib/particles.cr`.

For every generated particle ID, the spec composes a binary payload from the codec's field layout and checks the captured bytes and reader position, with an untouched sentinel after the payload. A list containing all generated particles gets the same checks. Every vibration position source gets its own fixture. New codec names fail fixture construction until somebody supplies a body, including new position-source codecs. No registry entries are skipped.

At minecraft-data revision `e4fda1fb3edd7c3f416aefe64972d4eebb7664f3`, this exercises 714 particle entries across 6 enabled versions and 12 position-source entries. Those are observations at that pin, not expected counts in the tests. The specs follow the enabled versions, including 26.3; they add no 26.4 pre-release fixtures.

One fixture per non-simple codec family also loses its final byte and must raise `IO::EOFError`. Unknown particle and position-source IDs have separate error checks. Item particles exercise the legacy slot order and the 775+ item-stack-template order with a component addition and removal.

## Container and slot cases

[`generated_container_content_spec.cr`](../../spec/packets/clientbound/generated_container_content_spec.cr) composes 24 cases per enabled protocol from seed `0x418c0ffee`. Each case has its own seed offset, so filtering one case does not change its inputs. Item IDs come from that protocol's `MCData.for(protocol).items`, choosing existing IDs on either side of the 1-byte VarInt boundary.

Each packet has at most 4 slots plus a cursor, at most 3 component additions/removals per stack with disjoint names, and at most 1 nested stack. Nested stacks have no further components. The generated packet body must fit in 512 bytes. The corpus varies empty stacks, VarInt widths, fixed-width RGB colors and component removals. Nested bundle contents appear before a repair-cost component, and packets include sibling slots and cursors to catch alignment mistakes.

The fixture builder writes primitive wire fields without calling `Slot#write` or packet serialization. Assertions compare parsed fields and component values with the case description, check slot numbers, and require exact consumption before the sentinel. Each top-level slot also goes through `Slot.read` separately. Encode/decode agreement alone would miss a shared reader/writer mistake.

The fixed `23 00 9d 9d 97` component anchor comes from the protocol 772 `dyed_color` capture in [`set_container_content_spec.cr`](../../spec/packets/clientbound/set_container_content_spec.cr). It asserts the component type, RGB value `0x009d9d97`, and 5-byte consumption independently of the generated component-ID lookup. The existing capture supplies wire evidence; the generated variations are synthetic cases, not additional vanilla captures.

Every generated packet also loses its final cursor byte. The only accepted result is `IO::EOFError`. A separate 5-byte malformed body (`00 00 02 00 00`) changes a valid packet's slot count from 1 to 2 without adding a slot. Reading the extra slot consumes the empty cursor, so the cursor read must raise the same exception. These tests do not try huge declared lengths or accept an arbitrary exception as success. An unexpected exception, a valid case that fails, or a malformed case that returns normally fails the spec.

Both groups reset the global protocol in `after_each`, including after a failed expectation.

## Reproducing a failure

Run the new groups twice to check reproducibility:

```sh
crystal spec spec/models/particle_spec.cr spec/packets/clientbound/generated_container_content_spec.cr
crystal spec spec/models/particle_spec.cr spec/packets/clientbound/generated_container_content_spec.cr
```

Container example names include the seed, protocol and case index. Assertion messages also include the slot or cursor where relevant. Filter on the sample entry label to isolate one (Spectator filters before interpolating the example name):

```sh
crystal spec spec/packets/clientbound/generated_container_content_spec.cr --example 'entry: {777, 3}'
```

The related packet and component regressions can run together:

```sh
crystal spec spec/models/particle_spec.cr \
  spec/packets/clientbound/generated_container_content_spec.cr \
  spec/packets/clientbound/set_entity_data_spec.cr \
  spec/inventory/component_parse_fixes_spec.cr \
  spec/packets/clientbound/set_container_content_spec.cr
```

When a case finds a bug, keep its seed/protocol/case, reduce the bytes without changing the failure, and add the minimized bytes as a named regression beside the affected reader's specs. Record the source version and relevant vanilla codec or existing verified capture. Assert decoded values and consumed length for valid inputs, or the specific expected exception for malformed inputs. A parser returning normally on malformed input needs an explicit failing assertion, not a comment saying it is malformed.

## Limits

Particle coverage checks the generated registry-to-binary-reader contract. It does not prove every field's full value range, particle behavior in a running client, or the correctness of the upstream generator itself.

The container corpus covers selected stable component layouts: damage, repair cost, dyed color and bundle contents, plus known component removals. It does not feed JSON item defaults into binary readers, and it does not claim to cover every data component, NBT tree, registry holder or recursive structure. Existing source-backed packet/component regressions remain useful alongside it.

Bounds apply to these test inputs, not to arbitrary network traffic. Passing them does not prove every parser has allocation or recursion limits. Long-running fuzz campaigns, arbitrary byte mutation and exhaustive malformed-length testing remain follow-up work outside the normal suite.
