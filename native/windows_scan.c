#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winioctl.h>

// Return the error in the same native call, before a Dart FFI transition.
__declspec(dllexport) DWORD wims_read_directory(
    HANDLE directory, int restart, void *buffer, DWORD length) {
  FILE_INFO_BY_HANDLE_CLASS info = restart
      ? FileIdExtdDirectoryRestartInfo : FileIdExtdDirectoryInfo;
  if (GetFileInformationByHandleEx(directory, info, buffer, length)) {
    return ERROR_SUCCESS;
  }
  return GetLastError();
}

__declspec(dllexport) DWORD wims_open_journal(const wchar_t *volume,
                                            HANDLE *handle) {
  *handle = CreateFileW(volume, MAXIMUM_ALLOWED,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
      NULL, OPEN_EXISTING, 0, NULL);
  return *handle == INVALID_HANDLE_VALUE ? GetLastError() : ERROR_SUCCESS;
}

__declspec(dllexport) DWORD wims_query_journal(HANDLE handle, void *buffer,
                                              DWORD capacity) {
  DWORD received = 0;
  if (!DeviceIoControl(handle, FSCTL_QUERY_USN_JOURNAL, NULL, 0,
                       buffer, capacity, &received, NULL)) {
    return GetLastError();
  }
  return received < sizeof(USN_JOURNAL_DATA_V0) ?
      ERROR_INVALID_DATA : ERROR_SUCCESS;
}

__declspec(dllexport) void wims_close_journal(HANDLE handle) {
  CloseHandle(handle);
}

__declspec(dllexport) DWORD wims_read_journal(HANDLE handle, LONGLONG start,
    DWORDLONG journal, int unprivileged, void *buffer, DWORD capacity,
    DWORD *received) {
  READ_USN_JOURNAL_DATA_V1 request = {0};
  request.StartUsn = start;
  request.ReasonMask = 0x7fffffffu;  // Skip records that report only CLOSE.
  request.UsnJournalID = journal;
  // Let Windows report newer record types too. The reader declines any
  // format it cannot interpret instead of silently losing those changes.
  request.MinMajorVersion = 2;
  request.MaxMajorVersion = 4;
  DWORD code = unprivileged ? FSCTL_READ_UNPRIVILEGED_USN_JOURNAL :
      FSCTL_READ_USN_JOURNAL;
  if (DeviceIoControl(handle, code, &request, sizeof(request),
                      buffer, capacity, received, NULL)) {
    return ERROR_SUCCESS;
  }
  return GetLastError();
}

__declspec(dllexport) DWORD wims_directory_identity(const wchar_t *path,
                                                    BYTE *identity) {
  HANDLE handle = CreateFileW(path, FILE_READ_ATTRIBUTES,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
      OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
      NULL);
  if (handle == INVALID_HANDLE_VALUE) return GetLastError();
  FILE_ID_INFO info;
  FILE_BASIC_INFO attributes;
  DWORD result = ERROR_SUCCESS;
  if (!GetFileInformationByHandleEx(handle, FileBasicInfo, &attributes,
                                  sizeof(attributes)) ||
      !GetFileInformationByHandleEx(handle, FileIdInfo, &info, sizeof(info))) {
    result = GetLastError();
  } else if (!(attributes.FileAttributes & FILE_ATTRIBUTE_DIRECTORY) ||
              (attributes.FileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT |
                  FILE_ATTRIBUTE_OFFLINE | FILE_ATTRIBUTE_RECALL_ON_OPEN |
                  FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS))) {
    result = ERROR_DIRECTORY;
  } else {
    CopyMemory(identity, info.FileId.Identifier, sizeof(info.FileId.Identifier));
  }
  CloseHandle(handle);
  return result;
}

static HANDLE open_by_id(HANDLE volume, const BYTE *identity) {
  FILE_ID_DESCRIPTOR descriptor = {0};
  descriptor.dwSize = sizeof(descriptor);
  descriptor.Type = FileIdType;  // NTFS file references are 64-bit.
  CopyMemory(&descriptor.FileId, identity, sizeof(descriptor.FileId));
  return OpenFileById(volume, &descriptor, FILE_READ_ATTRIBUTES,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
      FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT |
      FILE_FLAG_OPEN_NO_RECALL);
}

__declspec(dllexport) DWORD wims_path_by_id(HANDLE volume, const BYTE *identity,
                                          wchar_t *path, DWORD capacity) {
  HANDLE handle = open_by_id(volume, identity);
  if (handle == INVALID_HANDLE_VALUE) return GetLastError();
  DWORD length = GetFinalPathNameByHandleW(handle, path, capacity,
                                         FILE_NAME_NORMALIZED | VOLUME_NAME_GUID);
  DWORD result = length == 0 ? GetLastError() :
      length >= capacity ? ERROR_INSUFFICIENT_BUFFER : ERROR_SUCCESS;
  CloseHandle(handle);
  return result;
}

__declspec(dllexport) DWORD wims_hard_link_info(HANDLE volume,
    const BYTE *identity, LONGLONG *values) {
  HANDLE handle = open_by_id(volume, identity);
  if (handle == INVALID_HANDLE_VALUE) return GetLastError();
  FILE_BASIC_INFO basic;
  FILE_STANDARD_INFO standard;
  DWORD result = ERROR_SUCCESS;
  if (!GetFileInformationByHandleEx(handle, FileBasicInfo, &basic, sizeof(basic)) ||
      !GetFileInformationByHandleEx(handle, FileStandardInfo, &standard,
                                    sizeof(standard))) {
    result = GetLastError();
  } else if (standard.Directory || standard.DeletePending ||
      (basic.FileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT |
          FILE_ATTRIBUTE_OFFLINE | FILE_ATTRIBUTE_RECALL_ON_OPEN |
          FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS))) {
    result = ERROR_FILE_NOT_FOUND;
  } else {
    values[0] = standard.EndOfFile.QuadPart;
    values[1] = standard.AllocationSize.QuadPart;
    values[2] = basic.LastWriteTime.QuadPart;
    if (basic.FileAttributes & (FILE_ATTRIBUTE_COMPRESSED |
                               FILE_ATTRIBUTE_SPARSE_FILE)) {
      FILE_COMPRESSION_INFO compression;
      if (GetFileInformationByHandleEx(handle, FileCompressionInfo, &compression,
                                      sizeof(compression))) {
        values[1] = compression.CompressedFileSize.QuadPart;
      } else {
        result = GetLastError();
      }
    }
  }
  CloseHandle(handle);
  return result;
}

