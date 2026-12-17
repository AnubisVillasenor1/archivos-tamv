#Requires -Version 5.1
<#
.SYNOPSIS
    Carga dinámicamente WinGetUtil.dll vía LoadLibrary/GetProcAddress desde PowerShell,
    construye un índice SQLite a partir de manifiestos YAML, lo prepara para empaquetado
    y calcula hashes criptográficos para comparación determinista.
#>

param(
    [Parameter(Mandatory = $true)]
    [string]$WinGetUtilDllPath,

    [Parameter(Mandatory = $true)]
    [string]$ManifestsRootDir,

    [Parameter(Mandatory = $true)]
    [string]$OutputIndexPath,

    [uint32]$MajorVersion = [uint32]::MaxValue, # WINGET_SQLITE_INDEX_VERSION_LATEST ((UINT32)-1)
    [uint32]$MinorVersion = [uint32]::MaxValue
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# 1. Definición de puente nativo (LoadLibrary + Delegados __stdcall equivalentes a WinGetUtil.h)
$NativeBridgeCode = @"
using System;
using System.Runtime.InteropServices;

public static class WinGetUtilNative
{
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern IntPtr LoadLibraryW(string lpLibFileName);

    [DllImport("kernel32.dll", CharSet = CharSet.Ansi, SetLastError = true)]
    public static extern IntPtr GetProcAddress(IntPtr hModule, string procName);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool FreeLibrary(IntPtr hModule);

    [UnmanagedFunctionPointer(CallingConvention.StdCall, CharSet = CharSet.Unicode)]
    public delegate int PFN_WinGetSQLiteIndexCreate(
        string filePath,
        uint majorVersion,
        uint minorVersion,
        out IntPtr index);

    [UnmanagedFunctionPointer(CallingConvention.StdCall, CharSet = CharSet.Unicode)]
    public delegate int PFN_WinGetSQLiteIndexAddManifest(
        IntPtr index,
        string manifestPath,
        string relativePath);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    public delegate int PFN_WinGetSQLiteIndexPrepareForPackaging(
        IntPtr index);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    public delegate int PFN_WinGetSQLiteIndexClose(
        IntPtr index);
}
"@

if (-not ("WinGetUtilNative" -as [type])) {
    Add-Type -TypeDefinition $NativeBridgeCode -Language CSharp
}

function Assert-HResult {
    param(
        [int]$HResult,
        [string]$Operation
    )
    if ($HResult -lt 0) {
        $hex = "0x{0:X8}" -f $HResult
        throw "Fallo en '$Operation' -> HRESULT: $hex ($HResult)"
    }
}

function Resolve-NativeDelegate {
    param(
        [IntPtr]$ModuleHandle,
        [string]$FunctionName,
        [Type]$DelegateType
    )
    $procPtr = [WinGetUtilNative]::GetProcAddress($ModuleHandle, $FunctionName)
    if ($procPtr -eq [IntPtr]::Zero) {
        $err = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
        throw "No se pudo resolver '$FunctionName' con GetProcAddress (Win32 Error: $err)."
    }
    return [Runtime.InteropServices.Marshal]::GetDelegateForFunctionPointer($procPtr, $DelegateType)
}

# Validación de rutas de entrada
$resolvedDll = (Resolve-Path -Path $WinGetUtilDllPath).Path
$resolvedManifestRoot = (Resolve-Path -Path $ManifestsRootDir).Path
$fullOutputPath = [System.IO.Path]::GetFullPath($OutputIndexPath)

if (Test-Path -Path $fullOutputPath) {
    Remove-Item -Path $fullOutputPath -Force
}

$hModule = [IntPtr]::Zero
$indexHandle = [IntPtr]::Zero
$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

try {
    Write-Host "[1/5] Cargando DLL nativa: $resolvedDll" -ForegroundColor Cyan
    $hModule = [WinGetUtilNative]::LoadLibraryW($resolvedDll)
    if ($hModule -eq [IntPtr]::Zero) {
        $err = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
        throw "LoadLibraryW falló para '$resolvedDll' (Win32 Error: $err). Verifica arquitectura x64/x86."
    }

    # Resolución dinámica de los 4 punteros a función
    $fnCreate  = Resolve-NativeDelegate $hModule "WinGetSQLiteIndexCreate" ([WinGetUtilNative+PFN_WinGetSQLiteIndexCreate])
    $fnAdd     = Resolve-NativeDelegate $hModule "WinGetSQLiteIndexAddManifest" ([WinGetUtilNative+PFN_WinGetSQLiteIndexAddManifest])
    $fnPrepare = Resolve-NativeDelegate $hModule "WinGetSQLiteIndexPrepareForPackaging" ([WinGetUtilNative+PFN_WinGetSQLiteIndexPrepareForPackaging])
    $fnClose   = Resolve-NativeDelegate $hModule "WinGetSQLiteIndexClose" ([WinGetUtilNative+PFN_WinGetSQLiteIndexClose])

    Write-Host "[2/5] Creando índice SQLite en: $fullOutputPath" -ForegroundColor Cyan
    $hr = $fnCreate.Invoke($fullOutputPath, $MajorVersion, $MinorVersion, [ref]$indexHandle)
    Assert-HResult -HResult $hr -Operation "WinGetSQLiteIndexCreate"

    Write-Host "[3/5] Indexando manifiestos desde: $resolvedManifestRoot" -ForegroundColor Cyan
    $manifestFiles = Get-ChildItem -Path $resolvedManifestRoot -Filter "*.yaml" -Recurse -File | Sort-Object FullName
    $indexedCount = 0

    foreach ($file in $manifestFiles) {
        # Calcula ruta relativa normalizada respecto a la raíz de manifiestos
        $relativePath = $file.FullName.Substring($resolvedManifestRoot.Length).TrimStart('\', '/')
        $hr = $fnAdd.Invoke($indexHandle, $file.FullName, $relativePath)
        Assert-HResult -HResult $hr -Operation "WinGetSQLiteIndexAddManifest ($relativePath)"
        $indexedCount++
    }

    Write-Host "[4/5] Ejecutando PrepareForPackaging..." -ForegroundColor Cyan
    $hr = $fnPrepare.Invoke($indexHandle)
    Assert-HResult -HResult $hr -Operation "WinGetSQLiteIndexPrepareForPackaging"

    Write-Host "[5/5] Cerrando manejador de índice..." -ForegroundColor Cyan
    $hr = $fnClose.Invoke($indexHandle)
    Assert-HResult -HResult $hr -Operation "WinGetSQLiteIndexClose"
    $indexHandle = [IntPtr]::Zero

    $stopwatch.Stop()

    # Evidencia criptográfica y métricas para comparación
    $hash256 = (Get-FileHash -Path $fullOutputPath -Algorithm SHA256).Hash
    $hash512 = (Get-FileHash -Path $fullOutputPath -Algorithm SHA512).Hash
    $fileSize = (Get-Item -Path $fullOutputPath).Length

    [PSCustomObject]@{
        Status           = "OK"
        OutputIndex      = $fullOutputPath
        ManifestsIndexed = $indexedCount
        SizeBytes        = $fileSize
        ElapsedMs        = $stopwatch.ElapsedMilliseconds
        SHA256           = $hash256
        SHA512           = $hash512
    }
}
finally {
    # Liberación fail-closed garantizada incluso ante excepción
    if ($indexHandle -ne [IntPtr]::Zero -and $hModule -ne [IntPtr]::Zero) {
        try {
            $fnCloseFallback = Resolve-NativeDelegate $hModule "WinGetSQLiteIndexClose" ([WinGetUtilNative+PFN_WinGetSQLiteIndexClose])
            [void]$fnCloseFallback.Invoke($indexHandle)
        } catch {}
    }
    if ($hModule -ne [IntPtr]::Zero) {
        [void][WinGetUtilNative]::FreeLibrary($hModule)
    }
}