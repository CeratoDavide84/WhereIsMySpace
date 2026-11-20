#include <windows.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <shellapi.h>
#include <wrl/client.h>

#include <cstdint>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

namespace {
using Microsoft::WRL::ComPtr;

enum Status : int32_t {
  kOk, kProtected, kUnavailable, kChanged, kCannotRecycle, kFailed
};

struct Ticket {
  FILE_ID_INFO identity;
  int64_t written;
  int64_t changed;
  int64_t size;
  uint32_t attributes;
  uint32_t reserved;
};
static_assert(sizeof(Ticket) == 56);

struct CloseFile {
  void operator()(HANDLE handle) const { CloseHandle(handle); }
};
using FileHandle = std::unique_ptr<void, CloseFile>;

bool SamePath(const std::wstring& a, const std::wstring& b) {
  return CompareStringOrdinal(a.c_str(), static_cast<int>(a.size()),
                              b.c_str(), static_cast<int>(b.size()), TRUE) ==
         CSTR_EQUAL;
}

bool AtOrBelow(const std::wstring& parent, const std::wstring& child) {
  return SamePath(parent, child) ||
         (child.size() > parent.size() && child[parent.size()] == L'\\' &&
          SamePath(parent, child.substr(0, parent.size())));
}

bool Protected(const std::wstring& path, const std::wstring& first) {
  const wchar_t* volume_items[] = {
      L"$Recycle.Bin", L"RECYCLER", L"System Volume Information", L"Recovery",
      L"Boot", L"EFI", L"pagefile.sys", L"swapfile.sys", L"hiberfil.sys",
      L"bootmgr", L"bootnxt", L"DumpStack.log.tmp"};
  for (const auto* item : volume_items) {
    if (SamePath(first, item)) return true;
  }
  wchar_t windows[MAX_PATH];
  const UINT length = GetWindowsDirectoryW(windows, ARRAYSIZE(windows));
  if (length == 0 || length >= ARRAYSIZE(windows) ||
      AtOrBelow(windows, path) || AtOrBelow(path, windows)) {
    return true;
  }
  const wchar_t* variables[] = {L"ProgramFiles", L"ProgramFiles(x86)",
                                L"ProgramW6432"};
  for (const auto* variable : variables) {
    wchar_t value[MAX_PATH];
    const DWORD count = GetEnvironmentVariableW(variable, value, ARRAYSIZE(value));
    if (count > 0 && count < ARRAYSIZE(value) &&
        (AtOrBelow(value, path) || AtOrBelow(path, value))) {
      return true;
    }
  }
  return false;
}

Status Validate(const std::wstring& path, const std::wstring& volume,
                bool directory, int64_t modified, int64_t size,
                const uint8_t* stored_id, std::vector<FileHandle>& parents,
                Ticket& ticket) {
  if (path.size() < 4 || path.size() >= 32760 ||
      path.find_first_of(L"/:*?\"<>|", 2) != std::wstring::npos ||
      path[1] != L':' || path[2] != L'\\' ||
      !((path[0] >= L'A' && path[0] <= L'Z') ||
        (path[0] >= L'a' && path[0] <= L'z'))) {
    return kProtected;
  }
  const std::wstring root = path.substr(0, 3);
  const auto first_end = path.find(L'\\', 3);
  if (Protected(path, path.substr(3, first_end - 3))) return kProtected;

  wchar_t identity[64];
  if (!GetVolumeNameForVolumeMountPointW(root.c_str(), identity,
                                         ARRAYSIZE(identity)) ||
      !SamePath(volume, identity)) {
    return kUnavailable;
  }
  wchar_t filesystem[32];
  if (GetDriveTypeW(root.c_str()) != DRIVE_FIXED ||
      !GetVolumeInformationW(root.c_str(), nullptr, 0, nullptr, nullptr,
                             nullptr, filesystem, ARRAYSIZE(filesystem)) ||
      !SamePath(filesystem, L"NTFS")) {
    return kCannotRecycle;
  }

  constexpr DWORD excluded = FILE_ATTRIBUTE_REPARSE_POINT |
      FILE_ATTRIBUTE_OFFLINE | FILE_ATTRIBUTE_RECALL_ON_OPEN |
      FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS;
  for (size_t start = 3;;) {
    const auto end = path.find(L'\\', start);
    const auto part = path.substr(start, end - start);
    if (part.empty() || part.back() == L'.' || part.back() == L' ' ||
        part.find_first_of(L"\x01\x02\x03\x04\x05\x06\x07\x08\t\n\v\f\r") !=
            std::wstring::npos) {
      return kProtected;
    }
    const bool target = end == std::wstring::npos;
    const std::wstring prefix = L"\\\\?\\" + path.substr(0, end);
    // Keep parent directories open without share-delete while Shell operates.
    const DWORD sharing = FILE_SHARE_READ | FILE_SHARE_WRITE |
                          (target ? FILE_SHARE_DELETE : 0);
    const HANDLE opened = CreateFileW(prefix.c_str(), FILE_READ_ATTRIBUTES,
        sharing, nullptr, OPEN_EXISTING,
        FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
    if (opened == INVALID_HANDLE_VALUE) return kUnavailable;
    FileHandle handle(opened);
    FILE_BASIC_INFO basic{};
    if (!GetFileInformationByHandleEx(opened, FileBasicInfo, &basic,
                                       sizeof(basic))) return kUnavailable;
    if (basic.FileAttributes & excluded) return kProtected;

    // Reject alternate spellings such as 8.3 aliases before handing the path
    // to the Shell. Those spellings can otherwise bypass protected prefixes.
    std::wstring resolved(prefix.size() + 1, L'\0');
    const DWORD chars = GetFinalPathNameByHandleW(
        opened, resolved.data(), static_cast<DWORD>(resolved.size()),
        FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
    if (chars == 0 || chars >= resolved.size()) return kProtected;
    resolved.resize(chars);
    if (!SamePath(resolved, prefix)) return kProtected;

    const bool is_directory = (basic.FileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
    if (target) {
      if (basic.FileAttributes & FILE_ATTRIBUTE_SYSTEM) return kProtected;
      FILE_STANDARD_INFO data{};
      if (!GetFileInformationByHandleEx(opened, FileIdInfo, &ticket.identity,
                                         sizeof(ticket.identity)) ||
          !GetFileInformationByHandleEx(opened, FileStandardInfo, &data,
                                         sizeof(data)) || data.DeletePending) {
        return kUnavailable;
      }
      constexpr int64_t kEpochMillis = 11644473600000LL;
      ticket.written = basic.LastWriteTime.QuadPart;
      ticket.changed = basic.ChangeTime.QuadPart;
      ticket.size = directory ? 0 : data.EndOfFile.QuadPart;
      ticket.attributes = basic.FileAttributes;
      if (is_directory != directory ||
          (modified != INT64_MIN && modified != ticket.written / 10000 - kEpochMillis) ||
          (!directory && size != ticket.size) ||
          (stored_id && std::memcmp(stored_id, ticket.identity.FileId.Identifier, 16))) {
        return kChanged;
      }
      return kOk;
    }
    if (!is_directory) return kChanged;
    parents.push_back(std::move(handle));
    start = end + 1;
  }
}

bool RecycleEnabled(const std::wstring& root, const std::wstring& volume) {
  constexpr wchar_t bit_bucket[] =
      L"Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\BitBucket";
  // A user or a volume can explicitly opt out of recycling.
  const std::wstring settings[] = {
      bit_bucket, std::wstring(bit_bucket) + L"\\Volume\\" +
          volume.substr(volume.find(L'{'), volume.find(L'}') - volume.find(L'{') + 1)};
  for (const auto& key : settings) {
    DWORD value = 0, length = sizeof(value);
    if (RegGetValueW(HKEY_CURRENT_USER, key.c_str(), L"NukeOnDelete",
                     RRF_RT_REG_DWORD, nullptr, &value, &length) == ERROR_SUCCESS &&
        value != 0) return false;
  }
  SHQUERYRBINFO info{};
  info.cbSize = sizeof(info);
  return SUCCEEDED(SHQueryRecycleBinW(root.c_str(), &info));
}

class RecycleProgress final : public IFileOperationProgressSink {
 public:
  RecycleProgress(const std::wstring& path, const std::wstring& volume,
                  bool directory, int64_t modified, int64_t size,
                  const uint8_t* id, const Ticket& expected)
      : path_(path), volume_(volume), directory_(directory), modified_(modified),
        size_(size), id_(id), expected_(expected) {}

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void** object) override {
    if (!object) return E_POINTER;
    *object = nullptr;
    if (iid != IID_IUnknown && iid != __uuidof(IFileOperationProgressSink)) {
      return E_NOINTERFACE;
    }
    *object = static_cast<IFileOperationProgressSink*>(this);
    AddRef();
    return S_OK;
  }
  ULONG STDMETHODCALLTYPE AddRef() override { return ++refs_; }
  ULONG STDMETHODCALLTYPE Release() override {
    const ULONG count = --refs_;
    if (count == 0) delete this;
    return count;
  }
  HRESULT STDMETHODCALLTYPE PreDeleteItem(DWORD flags, IShellItem* item) override {
    status = kCannotRecycle;
    if (!(flags & TSF_DELETE_RECYCLE_IF_POSSIBLE)) return E_ABORT;
    PWSTR name = nullptr;
    const HRESULT hr = item->GetDisplayName(SIGDN_FILESYSPATH, &name);
    const bool matches = SUCCEEDED(hr) && name && SamePath(path_, name);
    CoTaskMemFree(name);
    if (!matches) return E_ABORT;
    Ticket current{};
    std::vector<FileHandle> parents;
    status = Validate(path_, volume_, directory_, modified_, size_, id_, parents, current);
    if (status != kOk) return E_ABORT;
    if (std::memcmp(&expected_, &current, sizeof(Ticket))) {
      status = kChanged;
      return E_ABORT;
    }
    status = kFailed;
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE PostDeleteItem(DWORD, IShellItem*, HRESULT result,
                                            IShellItem* recycled) override {
    deleted = SUCCEEDED(result) && recycled != nullptr;
    error = result;
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE StartOperations() override { return S_OK; }
  HRESULT STDMETHODCALLTYPE FinishOperations(HRESULT) override { return S_OK; }
  HRESULT STDMETHODCALLTYPE PreRenameItem(DWORD, IShellItem*, LPCWSTR) override { return E_ABORT; }
  HRESULT STDMETHODCALLTYPE PostRenameItem(DWORD, IShellItem*, LPCWSTR, HRESULT, IShellItem*) override { return S_OK; }
  HRESULT STDMETHODCALLTYPE PreMoveItem(DWORD, IShellItem*, IShellItem*, LPCWSTR) override { return E_ABORT; }
  HRESULT STDMETHODCALLTYPE PostMoveItem(DWORD, IShellItem*, IShellItem*, LPCWSTR, HRESULT, IShellItem*) override { return S_OK; }
  HRESULT STDMETHODCALLTYPE PreCopyItem(DWORD, IShellItem*, IShellItem*, LPCWSTR) override { return E_ABORT; }
  HRESULT STDMETHODCALLTYPE PostCopyItem(DWORD, IShellItem*, IShellItem*, LPCWSTR, HRESULT, IShellItem*) override { return S_OK; }
  HRESULT STDMETHODCALLTYPE PreNewItem(DWORD, IShellItem*, LPCWSTR) override { return E_ABORT; }
  HRESULT STDMETHODCALLTYPE PostNewItem(DWORD, IShellItem*, LPCWSTR, LPCWSTR, DWORD, HRESULT, IShellItem*) override { return S_OK; }
  HRESULT STDMETHODCALLTYPE UpdateProgress(UINT, UINT) override { return S_OK; }
  HRESULT STDMETHODCALLTYPE ResetTimer() override { return S_OK; }
  HRESULT STDMETHODCALLTYPE PauseTimer() override { return S_OK; }
  HRESULT STDMETHODCALLTYPE ResumeTimer() override { return S_OK; }

  Status status = kFailed;
  HRESULT error = S_OK;
  bool deleted = false;

 private:
  ULONG refs_ = 1;
  const std::wstring& path_;
  const std::wstring& volume_;
  const bool directory_;
  const int64_t modified_;
  const int64_t size_;
  const uint8_t* id_;
  const Ticket& expected_;
};

struct UninitializeCom {
  ~UninitializeCom() { CoUninitialize(); }
};
}  // namespace

extern "C" __declspec(dllexport) int32_t wims_recycle(
    const wchar_t* name, const wchar_t* volume_name, int32_t execute,
    int32_t directory, int64_t modified, int64_t size, const uint8_t* stored_id,
    uint8_t* token, int32_t* error) {
  const std::wstring path(name), volume(volume_name);
  std::vector<FileHandle> parents;
  Ticket current{};
  const Status status = Validate(path, volume, directory != 0, modified, size,
                                 stored_id, parents, current);
  if (status != kOk) return status;
  if (execute && std::memcmp(token, &current, sizeof(current))) return kChanged;
  *error = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
  if (FAILED(*error)) return kFailed;
  const UninitializeCom com;
  if (!RecycleEnabled(path.substr(0, 3), volume)) return kCannotRecycle;
  if (!execute) {
    std::memcpy(token, &current, sizeof(current));
    return kOk;
  }
  ComPtr<IShellItem> item;
  *error = SHCreateItemFromParsingName(path.c_str(), nullptr, IID_PPV_ARGS(&item));
  if (FAILED(*error)) return kFailed;
  ComPtr<IFileOperation> operation;
  *error = CoCreateInstance(CLSID_FileOperation, nullptr, CLSCTX_INPROC_SERVER,
                            IID_PPV_ARGS(&operation));
  if (FAILED(*error)) return kFailed;
  *error = operation->SetOperationFlags(
      FOFX_RECYCLEONDELETE | FOFX_ADDUNDORECORD | FOF_ALLOWUNDO |
      FOF_WANTNUKEWARNING | FOF_NOERRORUI | FOFX_EARLYFAILURE |
      FOF_NO_CONNECTED_ELEMENTS | FOF_SILENT);
  if (FAILED(*error)) return kFailed;
  ComPtr<RecycleProgress> progress;
  progress.Attach(new RecycleProgress(path, volume, directory != 0, modified,
                                      size, stored_id, current));
  *error = operation->DeleteItem(item.Get(), progress.Get());
  if (FAILED(*error)) return kFailed;
  *error = operation->PerformOperations();
  if (progress->deleted) return kOk;
  if (FAILED(progress->error)) *error = progress->error;
  return progress->status;
}
