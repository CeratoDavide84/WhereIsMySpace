param(
    [Parameter(Mandatory)]
    [string] $Destination,

    [ValidateRange(0, 1000000)]
    [int] $SmallFiles = 0
)

$ErrorActionPreference = 'Stop'
$target = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
if (Test-Path -LiteralPath $target) {
    throw "Indicare una nuova cartella per i dati sintetici: $target"
}

if (-not ('WimsFixture.SparseFile' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using Microsoft.Win32.SafeHandles;

namespace WimsFixture {
    public static class SparseFile {
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool DeviceIoControl(
            SafeFileHandle file, uint command, IntPtr input, uint inputSize,
            IntPtr output, uint outputSize, out uint written, IntPtr overlapped);

        public static void Create(string path, long length) {
            const uint SetSparse = 0x000900c4;
            using (var stream = new FileStream(path, FileMode.CreateNew)) {
                uint written;
                if (!DeviceIoControl(stream.SafeFileHandle, SetSparse,
                    IntPtr.Zero, 0, IntPtr.Zero, 0, out written, IntPtr.Zero)) {
                    throw new Win32Exception(Marshal.GetLastWin32Error());
                }
                stream.SetLength(length);
            }
        }

        public static void CreateSmallFiles(string root, int count, int firstProject) {
            byte[] content = new byte[] { 0 };
            Parallel.For(firstProject, (count + 249) / 250,
                         new ParallelOptions { MaxDegreeOfParallelism = 4 }, project => {
                int first = project * 250;
                string output = Path.Combine(
                    root, string.Format("Progetto_{0:D4}", project),
                    "build", "objects");
                Directory.CreateDirectory(output);
                for (int n = 0; n < 250 && first + n < count; n++) {
                    File.WriteAllBytes(
                        Path.Combine(output, string.Format("oggetto_{0:D3}.tmp", n)),
                        content);
                }
            });
        }
    }
}
'@
}

function Add-SizedFile([string] $RelativePath, [long] $Bytes) {
    $file = Join-Path $target $RelativePath
    [void] [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($file))
    [WimsFixture.SparseFile]::Create($file, $Bytes)
}

Add-SizedFile 'App Desktop\build\windows\release\pacchetto.bin' (5GB)
Add-SizedFile 'App Desktop\build\windows\debug\simboli.bin' (360MB)
Add-SizedFile 'Esperimenti AI\checkpoint-0120.safetensors' (2GB)
Add-SizedFile 'Esperimenti AI\modello.onnx' (180MB)
Add-SizedFile 'Archivio\anteprima.mp4' (810MB)
Add-SizedFile 'Risorse\texture.bin' (240MB)
Add-SizedFile 'report.csv' 512KB
Add-SizedFile 'note.txt' 64KB

[WimsFixture.SparseFile]::CreateSmallFiles($target, $SmallFiles, 0)

[PSCustomObject] @{
    Path = $target
    SmallFiles = $SmallFiles
    ExpectedLogicalBytes = 7GB + 1590MB + 576KB + $SmallFiles
}
