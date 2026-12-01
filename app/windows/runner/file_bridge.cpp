#include "file_bridge.h"
#include <flutter/standard_method_codec.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <wrl/client.h>
#include <filesystem>
#include "utils.h"

using flutter::EncodableValue;
using Microsoft::WRL::ComPtr;

std::unique_ptr<flutter::MethodChannel<EncodableValue>> CreateFilesChannel(
    flutter::BinaryMessenger* messenger, HWND owner) {
  auto channel = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "dev.starmd/files", &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler([owner](const auto& call, auto result) {
    if (call.method_name() == "root") {
      PWSTR folder = nullptr;
      if (FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &folder))) {
        result->Error("root_failed");
        return;
      }
      const auto root = std::filesystem::path(folder) / L"StarMD" / L"workspace";
      CoTaskMemFree(folder);
      result->Success(EncodableValue(Utf8FromUtf16(root.c_str())));
    } else if (call.method_name() == "pick" || call.method_name() == "pickDirectory") {
      const bool pick_directory = call.method_name() == "pickDirectory";
      ComPtr<IFileOpenDialog> dialog;
      if (FAILED(CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(&dialog)))) {
        result->Error("picker_failed");
        return;
      }
      dialog->SetOptions(FOS_PATHMUSTEXIST | FOS_FORCEFILESYSTEM |
                         (pick_directory ? FOS_PICKFOLDERS : FOS_FILEMUSTEXIST));
      const HRESULT shown = dialog->Show(owner);
      if (shown == HRESULT_FROM_WIN32(ERROR_CANCELLED)) {
        result->Success();
        return;
      }
      ComPtr<IShellItem> item;
      PWSTR selected = nullptr;
      if (FAILED(shown) || FAILED(dialog->GetResult(&item)) ||
          FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &selected))) {
        result->Error("picker_failed");
        return;
      }
      const std::filesystem::path path(selected);
      CoTaskMemFree(selected);
      if (pick_directory) {
        result->Success(EncodableValue(Utf8FromUtf16(path.c_str())));
        return;
      }
      result->Success(EncodableValue(flutter::EncodableMap{
          {EncodableValue("path"), EncodableValue(Utf8FromUtf16(path.c_str()))},
          {EncodableValue("name"), EncodableValue(Utf8FromUtf16(path.filename().c_str()))},
      }));
    } else {
      result->NotImplemented();
    }
  });
  return channel;
}
