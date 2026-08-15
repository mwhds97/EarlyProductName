#include <ntifs.h>

#define EPN_MAX_PRODUCT_NAME_CHARS 128u
#define EPN_MAX_SERVICE_PATH_CHARS 256u
#define EPN_MAX_DIAGNOSTIC_NAME_CHARS 64u
#define EPN_REINITIALIZE_PASSES 3u
#define EPN_TARGET_COUNT 3u
#define EPN_DIAGNOSTIC_SCHEMA 0x00010003u
#define EPN_FAST_RETRY_INTERVAL_100NS (-200000LL)
#define EPN_SLOW_RETRY_INTERVAL_100NS (-10000000LL)
#define EPN_FAST_RETRY_LIMIT 250u

/*
 * Used only when the driver's Parameters\ProductName registry value is
 * absent or invalid. The INF supplies a configurable default value.
 */
static WCHAR g_ProductName[EPN_MAX_PRODUCT_NAME_CHARS] =
    L"Custom System Product";

static ULONG g_ProductNameBytes =
    (ULONG)sizeof(L"Custom System Product");

static WCHAR g_ServiceRegistryPathBuffer[EPN_MAX_SERVICE_PATH_CHARS];
static UNICODE_STRING g_ServiceRegistryPath;

typedef struct _EPN_TARGET_DESCRIPTOR {
    PCWSTR RegistryPath;
    PCWSTR DiagnosticPrefix;
    PCSTR DebugName;
} EPN_TARGET_DESCRIPTOR, *PEPN_TARGET_DESCRIPTOR;

typedef struct _EPN_MONITOR_CONTEXT {
    const EPN_TARGET_DESCRIPTOR *Target;
    PUNICODE_STRING ServiceRegistryPath;
} EPN_MONITOR_CONTEXT, *PEPN_MONITOR_CONTEXT;

static const EPN_TARGET_DESCRIPTOR g_Targets[EPN_TARGET_COUNT] = {
    {
        L"\\Registry\\Machine\\HARDWARE"
        L"\\DESCRIPTION\\System\\BIOS",
        L"Bios",
        "BIOS"
    },
    {
        L"\\Registry\\Machine\\SYSTEM"
        L"\\CurrentControlSet\\Control\\SystemInformation",
        L"SystemInfo",
        "SystemInformation"
    },
    {
        L"\\Registry\\Machine\\SYSTEM"
        L"\\HardwareConfig\\Current",
        L"HardwareConfig",
        "HardwareConfig"
    }
};

static EPN_MONITOR_CONTEXT g_MonitorContexts[EPN_TARGET_COUNT];

DRIVER_INITIALIZE DriverEntry;
DRIVER_REINITIALIZE EpnDriverReinitialize;
KSTART_ROUTINE EpnMonitorThread;

typedef union _EPN_VALUE_BUFFER {
    KEY_VALUE_PARTIAL_INFORMATION Information;
    UCHAR Bytes[
        FIELD_OFFSET(KEY_VALUE_PARTIAL_INFORMATION, Data) +
        EPN_MAX_PRODUCT_NAME_CHARS * sizeof(WCHAR)
    ];
} EPN_VALUE_BUFFER, *PEPN_VALUE_BUFFER;


_IRQL_requires_(PASSIVE_LEVEL)
static
NTSTATUS
EpnCaptureServiceRegistryPath(
    _In_ PUNICODE_STRING RegistryPath
)
{
    if (RegistryPath == NULL ||
        RegistryPath->Buffer == NULL ||
        RegistryPath->Length == 0) {

        return STATUS_INVALID_PARAMETER;
    }

    if (RegistryPath->Length >
        sizeof(g_ServiceRegistryPathBuffer) - sizeof(WCHAR)) {

        return STATUS_NAME_TOO_LONG;
    }

    RtlZeroMemory(
        g_ServiceRegistryPathBuffer,
        sizeof(g_ServiceRegistryPathBuffer)
    );

    RtlCopyMemory(
        g_ServiceRegistryPathBuffer,
        RegistryPath->Buffer,
        RegistryPath->Length
    );

    g_ServiceRegistryPath.Buffer = g_ServiceRegistryPathBuffer;
    g_ServiceRegistryPath.Length = RegistryPath->Length;
    g_ServiceRegistryPath.MaximumLength =
        (USHORT)sizeof(g_ServiceRegistryPathBuffer);

    return STATUS_SUCCESS;
}


_IRQL_requires_(PASSIVE_LEVEL)
static
NTSTATUS
EpnOpenParametersKey(
    _In_ PUNICODE_STRING RegistryPath,
    _In_ ACCESS_MASK DesiredAccess,
    _Out_ PHANDLE ParametersKey
)
{
    HANDLE serviceKey = NULL;
    OBJECT_ATTRIBUTES attributes;
    UNICODE_STRING parametersName;
    NTSTATUS status;

    *ParametersKey = NULL;

    InitializeObjectAttributes(
        &attributes,
        RegistryPath,
        OBJ_CASE_INSENSITIVE | OBJ_KERNEL_HANDLE,
        NULL,
        NULL
    );

    status = ZwOpenKey(
        &serviceKey,
        KEY_READ,
        &attributes
    );

    if (!NT_SUCCESS(status)) {
        return status;
    }

    RtlInitUnicodeString(&parametersName, L"Parameters");

    InitializeObjectAttributes(
        &attributes,
        &parametersName,
        OBJ_CASE_INSENSITIVE | OBJ_KERNEL_HANDLE,
        serviceKey,
        NULL
    );

    status = ZwOpenKey(
        ParametersKey,
        DesiredAccess,
        &attributes
    );

    ZwClose(serviceKey);
    return status;
}


_IRQL_requires_(PASSIVE_LEVEL)
static
NTSTATUS
EpnRecordDiagnosticDword(
    _In_ PUNICODE_STRING RegistryPath,
    _In_ PCWSTR ValueNameText,
    _In_ ULONG Value
)
{
    HANDLE parametersKey = NULL;
    UNICODE_STRING valueName;
    NTSTATUS status;

    status = EpnOpenParametersKey(
        RegistryPath,
        KEY_SET_VALUE,
        &parametersKey
    );

    if (!NT_SUCCESS(status)) {
        return status;
    }

    RtlInitUnicodeString(&valueName, ValueNameText);

    status = ZwSetValueKey(
        parametersKey,
        &valueName,
        0,
        REG_DWORD,
        &Value,
        (ULONG)sizeof(Value)
    );

    ZwClose(parametersKey);
    return status;
}


_IRQL_requires_(PASSIVE_LEVEL)
static
VOID
EpnRecordDiagnosticIfAvailable(
    _In_opt_ PUNICODE_STRING RegistryPath,
    _In_ PCWSTR ValueNameText,
    _In_ ULONG Value
)
{
    if (RegistryPath != NULL) {
        (VOID)EpnRecordDiagnosticDword(
            RegistryPath,
            ValueNameText,
            Value
        );
    }
}


static
NTSTATUS
EpnBuildTargetDiagnosticName(
    _In_ const EPN_TARGET_DESCRIPTOR *Target,
    _In_ PCWSTR Suffix,
    _Out_ PWSTR ValueName,
    _In_ ULONG ValueNameCharacters
)
{
    PCWSTR source;
    ULONG index = 0;

    if (Target == NULL ||
        Target->DiagnosticPrefix == NULL ||
        Suffix == NULL ||
        ValueName == NULL ||
        ValueNameCharacters == 0) {

        return STATUS_INVALID_PARAMETER;
    }

    source = Target->DiagnosticPrefix;
    while (*source != L'\0') {
        if (index + 1u >= ValueNameCharacters) {
            return STATUS_NAME_TOO_LONG;
        }
        ValueName[index++] = *source++;
    }

    source = Suffix;
    while (*source != L'\0') {
        if (index + 1u >= ValueNameCharacters) {
            return STATUS_NAME_TOO_LONG;
        }
        ValueName[index++] = *source++;
    }

    ValueName[index] = L'\0';
    return STATUS_SUCCESS;
}


_IRQL_requires_(PASSIVE_LEVEL)
static
VOID
EpnRecordTargetDiagnosticIfAvailable(
    _In_opt_ PUNICODE_STRING RegistryPath,
    _In_ const EPN_TARGET_DESCRIPTOR *Target,
    _In_ PCWSTR Suffix,
    _In_ ULONG Value
)
{
    WCHAR valueName[EPN_MAX_DIAGNOSTIC_NAME_CHARS];
    NTSTATUS status;

    if (RegistryPath == NULL) {
        return;
    }

    status = EpnBuildTargetDiagnosticName(
        Target,
        Suffix,
        valueName,
        EPN_MAX_DIAGNOSTIC_NAME_CHARS
    );

    if (NT_SUCCESS(status)) {
        EpnRecordDiagnosticIfAvailable(
            RegistryPath,
            valueName,
            Value
        );
    }
}


_IRQL_requires_(PASSIVE_LEVEL)
static
NTSTATUS
EpnOpenTargetKey(
    _In_ const EPN_TARGET_DESCRIPTOR *Target,
    _In_ ACCESS_MASK DesiredAccess,
    _Out_ PHANDLE TargetKey
)
{
    UNICODE_STRING keyName;
    OBJECT_ATTRIBUTES attributes;

    *TargetKey = NULL;

    RtlInitUnicodeString(&keyName, Target->RegistryPath);

    InitializeObjectAttributes(
        &attributes,
        &keyName,
        OBJ_CASE_INSENSITIVE | OBJ_KERNEL_HANDLE,
        NULL,
        NULL
    );

    return ZwOpenKey(
        TargetKey,
        DesiredAccess,
        &attributes
    );
}


_IRQL_requires_(PASSIVE_LEVEL)
static
NTSTATUS
EpnQuerySystemProductNameMatches(
    _In_ HANDLE TargetKey,
    _Out_ PBOOLEAN Matches
)
{
    UNICODE_STRING valueName;
    EPN_VALUE_BUFFER queryBuffer = { 0 };
    PKEY_VALUE_PARTIAL_INFORMATION information;
    ULONG resultLength = 0;
    NTSTATUS status;

    *Matches = FALSE;
    RtlInitUnicodeString(&valueName, L"SystemProductName");

    information =
        (PKEY_VALUE_PARTIAL_INFORMATION)queryBuffer.Bytes;

    status = ZwQueryValueKey(
        TargetKey,
        &valueName,
        KeyValuePartialInformation,
        information,
        (ULONG)sizeof(queryBuffer.Bytes),
        &resultLength
    );

    if (!NT_SUCCESS(status)) {
        return status;
    }

    if (information->Type == REG_SZ &&
        information->DataLength == g_ProductNameBytes &&
        RtlCompareMemory(
            information->Data,
            g_ProductName,
            g_ProductNameBytes
        ) == (SIZE_T)g_ProductNameBytes) {

        *Matches = TRUE;
    }

    return STATUS_SUCCESS;
}


/*
 * Read the immutable configuration value installed by the INF:
 *
 * HKLM\SYSTEM\CurrentControlSet\Services\EarlyProductName
 *     \Parameters\ProductName
 */
_IRQL_requires_(PASSIVE_LEVEL)
static
NTSTATUS
EpnReadConfiguredProductName(
    _In_ PUNICODE_STRING RegistryPath
)
{
    HANDLE parametersKey = NULL;
    UNICODE_STRING valueName;
    EPN_VALUE_BUFFER queryBuffer = { 0 };
    PKEY_VALUE_PARTIAL_INFORMATION information;
    PCWSTR source;
    ULONG resultLength = 0;
    ULONG availableCharacters;
    ULONG length;
    NTSTATUS status;

    status = EpnOpenParametersKey(
        RegistryPath,
        KEY_QUERY_VALUE,
        &parametersKey
    );

    if (!NT_SUCCESS(status)) {
        return status;
    }

    RtlInitUnicodeString(&valueName, L"ProductName");

    information =
        (PKEY_VALUE_PARTIAL_INFORMATION)queryBuffer.Bytes;

    status = ZwQueryValueKey(
        parametersKey,
        &valueName,
        KeyValuePartialInformation,
        information,
        (ULONG)sizeof(queryBuffer.Bytes),
        &resultLength
    );

    if (!NT_SUCCESS(status)) {
        goto Exit;
    }

    if (information->Type != REG_SZ ||
        information->DataLength == 0 ||
        (information->DataLength % sizeof(WCHAR)) != 0) {

        status = STATUS_OBJECT_TYPE_MISMATCH;
        goto Exit;
    }

    source = (PCWSTR)information->Data;
    availableCharacters =
        information->DataLength / (ULONG)sizeof(WCHAR);

    for (length = 0;
         length < availableCharacters && source[length] != L'\0';
         ++length) {
        /* Locate the first string terminator. */
    }

    if (length == 0) {
        status = STATUS_INVALID_PARAMETER;
        goto Exit;
    }

    if (length >= EPN_MAX_PRODUCT_NAME_CHARS) {
        status = STATUS_NAME_TOO_LONG;
        goto Exit;
    }

    RtlZeroMemory(g_ProductName, sizeof(g_ProductName));

    RtlCopyMemory(
        g_ProductName,
        source,
        length * sizeof(WCHAR)
    );

    g_ProductName[length] = L'\0';
    g_ProductNameBytes =
        (length + 1u) * (ULONG)sizeof(WCHAR);

    status = STATUS_SUCCESS;

Exit:
    if (parametersKey != NULL) {
        ZwClose(parametersKey);
    }

    return status;
}


/* Set SystemProductName on one already-open target registry key. */
_IRQL_requires_(PASSIVE_LEVEL)
static
NTSTATUS
EpnSetSystemProductNameOnOpenKey(
    _In_ HANDLE TargetKey,
    _Out_ PNTSTATUS ReadbackStatus,
    _Out_ PBOOLEAN ReadbackMatches
)
{
    UNICODE_STRING valueName;
    NTSTATUS setStatus;
    NTSTATUS status;

    *ReadbackStatus = STATUS_UNSUCCESSFUL;
    *ReadbackMatches = FALSE;

    RtlInitUnicodeString(&valueName, L"SystemProductName");

    setStatus = ZwSetValueKey(
        TargetKey,
        &valueName,
        0,
        REG_SZ,
        g_ProductName,
        g_ProductNameBytes
    );

    if (!NT_SUCCESS(setStatus)) {
        *ReadbackStatus = setStatus;
        return setStatus;
    }

    status = EpnQuerySystemProductNameMatches(
        TargetKey,
        ReadbackMatches
    );

    *ReadbackStatus = status;

    if (NT_SUCCESS(status) && !*ReadbackMatches) {
        *ReadbackStatus = STATUS_DATA_ERROR;
    }

    return setStatus;
}


_IRQL_requires_(PASSIVE_LEVEL)
static
NTSTATUS
EpnSetSystemProductName(
    _In_ const EPN_TARGET_DESCRIPTOR *Target,
    _Out_ PNTSTATUS ReadbackStatus,
    _Out_ PBOOLEAN ReadbackMatches
)
{
    HANDLE targetKey = NULL;
    NTSTATUS status;

    *ReadbackStatus = STATUS_UNSUCCESSFUL;
    *ReadbackMatches = FALSE;

    status = EpnOpenTargetKey(
        Target,
        KEY_SET_VALUE | KEY_QUERY_VALUE,
        &targetKey
    );

    if (!NT_SUCCESS(status)) {
        *ReadbackStatus = status;
        return status;
    }

    status = EpnSetSystemProductNameOnOpenKey(
        targetKey,
        ReadbackStatus,
        ReadbackMatches
    );

    ZwClose(targetKey);
    return status;
}


/*
 * Keep a notification armed before checking the current value. This ordering
 * guarantees that a write occurring between the query and the wait still
 * signals the event. A correction changes the value and therefore also
 * completes the notification before the thread waits.
 */
_Use_decl_annotations_
VOID
EpnMonitorThread(
    PVOID StartContext
)
{
    PEPN_MONITOR_CONTEXT monitorContext;
    const EPN_TARGET_DESCRIPTOR *target;
    PUNICODE_STRING registryPath;
    HANDLE eventHandle = NULL;
    HANDLE targetKey = NULL;
    OBJECT_ATTRIBUTES eventAttributes;
    IO_STATUS_BLOCK ioStatusBlock;
    LARGE_INTEGER retryInterval;
    BOOLEAN haveOpenStatus = FALSE;
    BOOLEAN matches;
    BOOLEAN readbackMatches;
    NTSTATUS eventStatus;
    NTSTATUS lastOpenStatus = STATUS_UNSUCCESSFUL;
    NTSTATUS notifyStatus;
    NTSTATUS openStatus;
    NTSTATUS queryStatus;
    NTSTATUS readbackStatus;
    NTSTATUS waitStatus;
    NTSTATUS writeStatus;
    ULONG correctionCount = 0;
    ULONG openRetryCount = 0;
    ULONG wakeCount = 0;

    monitorContext = (PEPN_MONITOR_CONTEXT)StartContext;
    target = monitorContext->Target;
    registryPath = monitorContext->ServiceRegistryPath;

    InitializeObjectAttributes(
        &eventAttributes,
        NULL,
        OBJ_KERNEL_HANDLE,
        NULL,
        NULL
    );

    eventStatus = ZwCreateEvent(
        &eventHandle,
        EVENT_MODIFY_STATE | SYNCHRONIZE,
        &eventAttributes,
        SynchronizationEvent,
        FALSE
    );

    EpnRecordTargetDiagnosticIfAvailable(
        registryPath,
        target,
        L"MonitorEventCreateStatus",
        (ULONG)eventStatus
    );

    if (!NT_SUCCESS(eventStatus)) {
        (VOID)PsTerminateSystemThread(eventStatus);
        return;
    }

    for (;;) {
        openStatus = EpnOpenTargetKey(
            target,
            KEY_NOTIFY | KEY_QUERY_VALUE | KEY_SET_VALUE,
            &targetKey
        );

        if (!haveOpenStatus || openStatus != lastOpenStatus) {
            EpnRecordTargetDiagnosticIfAvailable(
                registryPath,
                target,
                L"MonitorOpenStatus",
                (ULONG)openStatus
            );
            lastOpenStatus = openStatus;
            haveOpenStatus = TRUE;
        }

        if (!NT_SUCCESS(openStatus)) {
            retryInterval.QuadPart =
                openRetryCount < EPN_FAST_RETRY_LIMIT ?
                    EPN_FAST_RETRY_INTERVAL_100NS :
                    EPN_SLOW_RETRY_INTERVAL_100NS;

            if (openRetryCount != MAXULONG) {
                ++openRetryCount;
            }

            (VOID)KeDelayExecutionThread(
                KernelMode,
                FALSE,
                &retryInterval
            );
            continue;
        }

        openRetryCount = 0;
        EpnRecordTargetDiagnosticIfAvailable(
            registryPath,
            target,
            L"MonitorActive",
            1u
        );

        for (;;) {
            RtlZeroMemory(&ioStatusBlock, sizeof(ioStatusBlock));

            notifyStatus = ZwNotifyChangeKey(
                targetKey,
                eventHandle,
                NULL,
                NULL,
                &ioStatusBlock,
                REG_NOTIFY_CHANGE_LAST_SET,
                FALSE,
                NULL,
                0,
                TRUE
            );

            EpnRecordTargetDiagnosticIfAvailable(
                registryPath,
                target,
                L"MonitorNotifyStatus",
                (ULONG)notifyStatus
            );

            if (!NT_SUCCESS(notifyStatus)) {
                break;
            }

            queryStatus = EpnQuerySystemProductNameMatches(
                targetKey,
                &matches
            );

            EpnRecordTargetDiagnosticIfAvailable(
                registryPath,
                target,
                L"MonitorQueryStatus",
                (ULONG)queryStatus
            );
            EpnRecordTargetDiagnosticIfAvailable(
                registryPath,
                target,
                L"MonitorQueryMatches",
                matches ? 1u : 0u
            );

            if (!NT_SUCCESS(queryStatus) || !matches) {
                writeStatus = EpnSetSystemProductNameOnOpenKey(
                    targetKey,
                    &readbackStatus,
                    &readbackMatches
                );

                if (correctionCount != MAXULONG) {
                    ++correctionCount;
                }

                EpnRecordTargetDiagnosticIfAvailable(
                    registryPath,
                    target,
                    L"MonitorWriteStatus",
                    (ULONG)writeStatus
                );
                EpnRecordTargetDiagnosticIfAvailable(
                    registryPath,
                    target,
                    L"MonitorReadbackStatus",
                    (ULONG)readbackStatus
                );
                EpnRecordTargetDiagnosticIfAvailable(
                    registryPath,
                    target,
                    L"MonitorReadbackMatches",
                    readbackMatches ? 1u : 0u
                );
                EpnRecordTargetDiagnosticIfAvailable(
                    registryPath,
                    target,
                    L"MonitorCorrectionCount",
                    correctionCount
                );
            }

            waitStatus = ZwWaitForSingleObject(
                eventHandle,
                FALSE,
                NULL
            );

            EpnRecordTargetDiagnosticIfAvailable(
                registryPath,
                target,
                L"MonitorWaitStatus",
                (ULONG)waitStatus
            );

            if (!NT_SUCCESS(waitStatus)) {
                break;
            }

            EpnRecordTargetDiagnosticIfAvailable(
                registryPath,
                target,
                L"MonitorNotificationCompletionStatus",
                (ULONG)ioStatusBlock.Status
            );

            if (!NT_SUCCESS(ioStatusBlock.Status)) {
                break;
            }

            if (wakeCount != MAXULONG) {
                ++wakeCount;
            }

            EpnRecordTargetDiagnosticIfAvailable(
                registryPath,
                target,
                L"MonitorWakeCount",
                wakeCount
            );
        }

        ZwClose(targetKey);
        targetKey = NULL;

        EpnRecordTargetDiagnosticIfAvailable(
            registryPath,
            target,
            L"MonitorActive",
            0u
        );

        retryInterval.QuadPart = EPN_FAST_RETRY_INTERVAL_100NS;
        (VOID)KeDelayExecutionThread(
            KernelMode,
            FALSE,
            &retryInterval
        );
    }
}


_IRQL_requires_(PASSIVE_LEVEL)
static
NTSTATUS
EpnStartMonitorThread(
    _In_ PEPN_MONITOR_CONTEXT MonitorContext
)
{
    HANDLE threadHandle = NULL;
    OBJECT_ATTRIBUTES threadAttributes;
    NTSTATUS status;

    InitializeObjectAttributes(
        &threadAttributes,
        NULL,
        OBJ_KERNEL_HANDLE,
        NULL,
        NULL
    );

    status = PsCreateSystemThread(
        &threadHandle,
        THREAD_ALL_ACCESS,
        &threadAttributes,
        NULL,
        NULL,
        EpnMonitorThread,
        MonitorContext
    );

    if (NT_SUCCESS(status)) {
        ZwClose(threadHandle);
    }

    return status;
}


/*
 * The normal driver-reinitialization queue runs after other drivers have had
 * an opportunity to initialize. Requeueing places each additional pass after
 * other queued reinitialization callbacks, which is later than the boot-only
 * reinitialization point used by version 1.0.
 */
_Use_decl_annotations_
VOID
EpnDriverReinitialize(
    PDRIVER_OBJECT DriverObject,
    PVOID Context,
    ULONG Count
)
{
    PUNICODE_STRING registryPath;
    BOOLEAN readbackMatches;
    NTSTATUS readbackStatus;
    NTSTATUS writeStatus;
    ULONG targetIndex;

    registryPath = (PUNICODE_STRING)Context;

    for (targetIndex = 0;
         targetIndex < EPN_TARGET_COUNT;
         ++targetIndex) {

        writeStatus = EpnSetSystemProductName(
            &g_Targets[targetIndex],
            &readbackStatus,
            &readbackMatches
        );

        EpnRecordTargetDiagnosticIfAvailable(
            registryPath,
            &g_Targets[targetIndex],
            L"ReinitializeWriteStatus",
            (ULONG)writeStatus
        );
        EpnRecordTargetDiagnosticIfAvailable(
            registryPath,
            &g_Targets[targetIndex],
            L"ReinitializeReadbackStatus",
            (ULONG)readbackStatus
        );
        EpnRecordTargetDiagnosticIfAvailable(
            registryPath,
            &g_Targets[targetIndex],
            L"ReinitializeReadbackMatches",
            readbackMatches ? 1u : 0u
        );

        DbgPrintEx(
            DPFLTR_IHVDRIVER_ID,
            NT_SUCCESS(writeStatus) && readbackMatches ?
                DPFLTR_INFO_LEVEL : DPFLTR_ERROR_LEVEL,
            "EarlyProductName: %s reinitialization pass %lu returned "
            "write=0x%08X readback=0x%08X match=%u\n",
            g_Targets[targetIndex].DebugName,
            Count,
            (ULONG)writeStatus,
            (ULONG)readbackStatus,
            readbackMatches ? 1u : 0u
        );
    }

    if (registryPath != NULL) {
        (VOID)EpnRecordDiagnosticDword(
            registryPath,
            L"ReinitializeCount",
            Count
        );
    }

    if (Count < EPN_REINITIALIZE_PASSES) {
        IoRegisterDriverReinitialization(
            DriverObject,
            EpnDriverReinitialize,
            Context
        );
    }
}


_Use_decl_annotations_
NTSTATUS
DriverEntry(
    PDRIVER_OBJECT DriverObject,
    PUNICODE_STRING RegistryPath
)
{
    BOOLEAN readbackMatches;
    NTSTATUS captureStatus;
    NTSTATUS configurationStatus;
    NTSTATUS monitorThreadStatus;
    NTSTATUS readbackStatus;
    NTSTATUS writeStatus;
    ULONG targetIndex;

    /*
     * This driver deliberately remains loaded for the lifetime of the kernel
     * session. It has no device object, symbolic link, dispatch table, or
     * user-controlled IOCTL surface.
     */
    DriverObject->DriverUnload = NULL;

    captureStatus =
        EpnCaptureServiceRegistryPath(RegistryPath);

    configurationStatus =
        EpnReadConfiguredProductName(RegistryPath);

    if (NT_SUCCESS(captureStatus)) {
        (VOID)EpnRecordDiagnosticDword(
            &g_ServiceRegistryPath,
            L"DiagnosticSchema",
            EPN_DIAGNOSTIC_SCHEMA
        );
        (VOID)EpnRecordDiagnosticDword(
            &g_ServiceRegistryPath,
            L"RegistryPathCaptureStatus",
            (ULONG)captureStatus
        );
        (VOID)EpnRecordDiagnosticDword(
            &g_ServiceRegistryPath,
            L"ConfigurationReadStatus",
            (ULONG)configurationStatus
        );
    }

    if (!NT_SUCCESS(configurationStatus)) {
        DbgPrintEx(
            DPFLTR_IHVDRIVER_ID,
            DPFLTR_WARNING_LEVEL,
            "EarlyProductName: configuration read returned 0x%08X; "
            "using compiled default\n",
            (ULONG)configurationStatus
        );
    }

    for (targetIndex = 0;
         targetIndex < EPN_TARGET_COUNT;
         ++targetIndex) {

        /* Earliest attempt, during boot-driver initialization. */
        writeStatus = EpnSetSystemProductName(
            &g_Targets[targetIndex],
            &readbackStatus,
            &readbackMatches
        );

        EpnRecordTargetDiagnosticIfAvailable(
            NT_SUCCESS(captureStatus) ? &g_ServiceRegistryPath : NULL,
            &g_Targets[targetIndex],
            L"InitialWriteStatus",
            (ULONG)writeStatus
        );
        EpnRecordTargetDiagnosticIfAvailable(
            NT_SUCCESS(captureStatus) ? &g_ServiceRegistryPath : NULL,
            &g_Targets[targetIndex],
            L"InitialReadbackStatus",
            (ULONG)readbackStatus
        );
        EpnRecordTargetDiagnosticIfAvailable(
            NT_SUCCESS(captureStatus) ? &g_ServiceRegistryPath : NULL,
            &g_Targets[targetIndex],
            L"InitialReadbackMatches",
            readbackMatches ? 1u : 0u
        );

        DbgPrintEx(
            DPFLTR_IHVDRIVER_ID,
            NT_SUCCESS(writeStatus) && readbackMatches ?
                DPFLTR_INFO_LEVEL : DPFLTR_ERROR_LEVEL,
            "EarlyProductName: %s initial write returned "
            "write=0x%08X readback=0x%08X match=%u\n",
            g_Targets[targetIndex].DebugName,
            (ULONG)writeStatus,
            (ULONG)readbackStatus,
            readbackMatches ? 1u : 0u
        );

        /* Each target can be created or overwritten independently. */
        g_MonitorContexts[targetIndex].Target =
            &g_Targets[targetIndex];
        g_MonitorContexts[targetIndex].ServiceRegistryPath =
            NT_SUCCESS(captureStatus) ? &g_ServiceRegistryPath : NULL;

        monitorThreadStatus = EpnStartMonitorThread(
            &g_MonitorContexts[targetIndex]
        );

        EpnRecordTargetDiagnosticIfAvailable(
            NT_SUCCESS(captureStatus) ? &g_ServiceRegistryPath : NULL,
            &g_Targets[targetIndex],
            L"MonitorThreadCreateStatus",
            (ULONG)monitorThreadStatus
        );

        DbgPrintEx(
            DPFLTR_IHVDRIVER_ID,
            NT_SUCCESS(monitorThreadStatus) ?
                DPFLTR_INFO_LEVEL : DPFLTR_ERROR_LEVEL,
            "EarlyProductName: %s monitor thread creation returned "
            "0x%08X\n",
            g_Targets[targetIndex].DebugName,
            (ULONG)monitorThreadStatus
        );
    }

    /*
     * Use the normal reinitialization queue rather than the earlier boot-only
     * queue. The initial DriverEntry write still happens at the earliest
     * opportunity, while these passes reconcile after later system drivers.
     */
    IoRegisterDriverReinitialization(
        DriverObject,
        EpnDriverReinitialize,
        NT_SUCCESS(captureStatus) ? &g_ServiceRegistryPath : NULL
    );

    /* Never make Windows unbootable merely because this optional write failed. */
    return STATUS_SUCCESS;
}
