# Synthetic audit reports

These tiny reports are invented test data. They are not extracted Minecraft data and do not describe a supported version.

Their structure follows vanilla's `PacketReport`, `RegistryDumpReport`, `BlockListReport`, and `RegistryComponentsReport` providers inspected in `extremeheat/extracted_minecraft_data` at `client26.3`. Tests copy this baseline into an isolated temporary directory and change individual observations.

`synthetic_unreported` deliberately has no component file. Vanilla's component provider omits empty component sets, so an absent individual file cannot establish whether defaults are empty or the input was truncated. The audit reports that uncertainty explicitly.
