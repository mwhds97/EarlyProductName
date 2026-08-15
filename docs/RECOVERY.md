# Recovery if Windows does not start

Take a VM checkpoint before installation. The driver is deliberately small and returns success on registry-write failure, but every new boot driver should be treated as capable of causing a startup failure.

## Option 1: Safe Mode or a working recovery boot

If you can reach an Administrator Command Prompt, disable the service for the next boot:

```cmd
sc.exe config EarlyProductName start= disabled
shutdown.exe /r /t 0
```

After Windows starts normally, run `scripts\Uninstall-Driver.ps1` as Administrator.

## Option 2: disable it from Windows Recovery Environment

1. Enter Windows Recovery Environment (WinRE).
2. Select **Troubleshoot > Advanced options > Command Prompt**.
3. Find the Windows volume. Its drive letter may not be `C:` in WinRE:

   ```cmd
   diskpart
   list volume
   exit
   dir D:\Windows
   ```

4. Replace `D:` below with the actual Windows volume and load the offline SYSTEM hive:

   ```cmd
   reg.exe load HKLM\OfflineSystem D:\Windows\System32\Config\SYSTEM
   reg.exe query HKLM\OfflineSystem\Select /v Current
   ```

5. Interpret `Current`. For example, `0x1` means `ControlSet001`; `0x2` means `ControlSet002`. Disable the driver in that control set:

   ```cmd
   reg.exe add HKLM\OfflineSystem\ControlSet001\Services\EarlyProductName /v Start /t REG_DWORD /d 4 /f
   ```

6. Always unload the hive cleanly, then restart:

   ```cmd
   reg.exe unload HKLM\OfflineSystem
   wpeutil reboot
   ```

If `Current` and `Default` point to different control sets, disable the service in both referenced control sets before rebooting.

## After recovery

Once Windows starts:

1. Run `scripts\Uninstall-Driver.ps1` as Administrator.
2. Restart if prompted and run it again to restore the persistent product-name projections and remove the package.
3. Inspect **CodeIntegrity > Operational** and `C:\Windows\INF\setupapi.dev.log` before attempting another build.
4. Restore the VM checkpoint if package state is uncertain.

Do not delete arbitrary files from `System32\DriverStore`. Driver Store packages must be removed with PnPUtil, DiUninstallDriver, or another supported servicing API.
