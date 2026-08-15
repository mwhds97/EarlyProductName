# Production signing

The included certificate workflow is only for an isolated test environment. A self-signed certificate trusted manually on the target is not a normal production kernel-mode signing path, and TESTSIGNING should not be enabled on production systems.

## Supported production path

1. Create an organization account in the [Microsoft Hardware Developer Program](https://learn.microsoft.com/windows-hardware/drivers/dashboard/hardware-program-register).
2. Complete the identity and code-signing certificate requirements currently shown by the dashboard.
3. Decide which Microsoft signing workflow applies to the driver and its distribution model:
   - Hardware Lab Kit / Windows Hardware Compatibility Program submission when certification and broad distribution are required;
   - attestation signing only when the current attestation policy explicitly supports the driver type, start behavior, target editions, and intended distribution.
4. Submit the complete CAB/package requested by the dashboard. The INF, SYS, symbols, architecture, and OS targets must match the submission metadata.
5. Use the Microsoft-returned signed artifacts exactly as returned. Do not alter the SYS, INF, or CAT afterward; any change invalidates the catalog relationship or signature.
6. Validate on a clean Secure Boot-enabled Windows 11 system with Driver Verifier and the applicable HLK tests before deployment.

Start with Microsoft's current [Driver signing](https://learn.microsoft.com/windows-hardware/drivers/install/driver-signing) and [Dashboard code signing](https://learn.microsoft.com/windows-hardware/drivers/dashboard/code-signing-reqs) documentation. Policies and accepted OS identifiers change over time, so verify them at submission time.

As of Microsoft's April 2026 guidance, HLK-tested dashboard signing is the recommended path. Attestation-signed drivers targeting retail audiences are not published through Windows Update; Microsoft describes continuing attestation support for specific testing scenarios. See [Driver signing options](https://learn.microsoft.com/windows-hardware/drivers/dashboard/driver-signing-offerings) and [Attestation signing](https://learn.microsoft.com/windows-hardware/drivers/dashboard/code-signing-attestation) for the current scope.

## Important issue for this design

This INF declares `StartType=0` (`BOOT_START`) solely to run early. Boot-start is normally reserved for drivers necessary to start Windows or access the boot volume. A registry customization driver is not boot-critical, so Microsoft certification or signing review may reject that architecture even if the code is technically valid.

Do not try to bypass Code Integrity or signature enforcement. If Microsoft will not sign this package as a boot driver, the supported choices are to use an accepted later start type, move the customization to an approved provisioning phase, or change the product requirement.

## Release checklist

- Replace the sample provider and version metadata in the INF.
- Use a reproducible release build from a controlled build environment.
- Run Code Analysis for Drivers and Driver Verifier tests.
- Preserve private symbols; submit public symbols only if required.
- Inspect the final Microsoft signature with `signtool verify /v /kp`.
- Install and uninstall on clean x64 systems with Secure Boot and Memory Integrity enabled.
- Exercise recovery from a failed boot in a representative encrypted system.
- Document ownership, update, revocation, and incident-response procedures.
