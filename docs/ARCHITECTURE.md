# Architecture and timing

## Boot sequence used by this project

1. Windows recognizes the service as `SERVICE_BOOT_START` from the INF's `StartType=0`.
2. The loader makes the image available and the I/O manager calls `DriverEntry` according to boot-driver group ordering.
3. `DriverEntry` reads `Parameters\ProductName` from the driver's service key.
4. It attempts to write `SystemProductName` as `REG_SZ` beneath each native target key:

   ```text
   \Registry\Machine\HARDWARE\DESCRIPTION\System\BIOS
   \Registry\Machine\SYSTEM\CurrentControlSet\Control\SystemInformation
   \Registry\Machine\SYSTEM\HardwareConfig\Current
   ```

5. It creates one dedicated kernel system thread for each target and registers `IoRegisterDriverReinitialization` from `DriverEntry`.
6. Each system thread independently retries opening its target every 20 ms while it is initially absent. After five seconds it backs off to one retry per second if that key still does not exist.
7. Once a key opens, its thread arms an asynchronous `ZwNotifyChangeKey` request before querying the value. It corrects a mismatch, waits for the one-shot notification, and then rearms before the next query. Arming before querying prevents a change between the query and wait from being missed.
8. Separately, the I/O manager invokes the reinitialization callback after other drivers have initialized. The callback writes all three values and requeues itself until three reconciliation passes have completed.

The INF places the service in the `Base` load-order group. Windows does not publish a contract guaranteeing that a third-party driver can run before every internal producer of these projections. The early write and later reconciliation mechanisms are therefore intentional. Version 1.0 used the boot-driver reinitialization queue. Version 1.1 moved to the later normal driver-reinitialization queue. Version 1.2 added an event-driven session monitor for the BIOS projection after diagnostics proved that a component could still restore the firmware-derived value after every finite pass. Version 1.3 applies that design independently to all three projections.

## Failure behavior

These registry edits are optional. `DriverEntry` always returns `STATUS_SUCCESS`, even if configuration reading, an initial write, or monitor-thread creation fails. A failure must not create a boot loop merely because a cosmetic registry value could not be changed.

For test diagnosis, the driver stores each operation's NTSTATUS and immediate read-back result beneath its administrator-protected `Parameters` key. Target-specific value names begin with `Bios`, `SystemInfo`, or `HardwareConfig`. `Verify-Driver.ps1` displays those values; they do not influence boot success.

The compiled fallback is `Custom System Product`. A valid service configuration replaces it. Names are limited to 127 UTF-16 code units plus the terminating null.

## Attack-surface choices

The driver has:

- no device object;
- no symbolic link;
- no dispatch table or IOCTLs;
- no user-controlled request path;
- no unload routine.

It has three driver-created system threads, three unnamed synchronization events, and their registry handles. Each thread blocks on a registry notification after initialization rather than polling continuously. Configuration is available only through the administrator-protected service registry key and is read during initialization.

The target-key handles and notifications remain active until kernel shutdown. Microsoft documents that an active registry notification can prevent its hive from being unloaded. This design is limited to the system-managed `HKLM\HARDWARE` and `HKLM\SYSTEM` hives and is not appropriate for a user-loadable hive. There is no unload routine, so uninstalling requires disabling the service and restarting first; this also ensures the monitor threads and queued callbacks cannot outlive the driver image.

## What changes and what does not

`HKLM\HARDWARE` is a volatile registry hive reconstructed each kernel boot. Its edited value therefore lasts only for that kernel session. The two `HKLM\SYSTEM` projections are persistent registry data; v1.3 keeps them synchronized during each session, and the two-stage uninstall restores them from the firmware-derived BIOS projection after the driver-disabled restart.

It does not modify:

- UEFI/BIOS firmware;
- SMBIOS tables in physical memory;
- the output of every firmware-query API;
- data that another component cached before the write;
- device serial numbers, UUIDs, security identities, or activation state.

Applications vary in where and when they obtain product identity. Test the exact consumer you control rather than assuming this registry write changes all views of the system.
