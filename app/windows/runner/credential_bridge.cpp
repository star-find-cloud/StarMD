#include "credential_bridge.h"
#include <windows.h>
#include <wincred.h>
#include <shellapi.h>
#include <flutter/standard_method_codec.h>
#include <algorithm>
#include <string>
#include <vector>

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
CreateCredentialChannel(flutter::BinaryMessenger* messenger) {
  auto channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "starmd/credentials", &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler([](const auto& call, auto result) {
    using flutter::EncodableValue;
    if (call.method_name() == "openChatGptAuthorization") {
      const auto* url = std::get_if<std::string>(call.arguments());
      if (!url || url->rfind("https://auth.openai.com/api/accounts/authorize?", 0) != 0 ||
          !std::all_of(url->begin(), url->end(), [](unsigned char c) {
            return c > 32 && c < 127 && c != '"' && c != '\\';
          })) {
        result->Error("invalid");
        return;
      }
      const std::wstring target(url->begin(), url->end());
      const auto status = ShellExecuteW(nullptr, L"open", target.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
      if (reinterpret_cast<INT_PTR>(status) <= 32) result->Error("unavailable");
      else result->Success();
      return;
    }
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (!args) { result->Error("invalid"); return; }
    const auto it = args->find(EncodableValue("key"));
    const auto* key = it == args->end() ? nullptr : std::get_if<std::string>(&it->second);
    if (!key || key->size() > 4096 || key->rfind("v1.", 0) != 0 ||
        !std::all_of(key->begin(), key->end(), [](unsigned char c) {
          return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
                 (c >= '0' && c <= '9') || c == '.' || c == '-' || c == '_';
        })) { result->Error("invalid"); return; }
    // Never enumerate credentials: each operation addresses one app-owned key.
    std::wstring target = L"StarMD/v1/" + std::wstring(key->begin(), key->end());
    if (call.method_name() == "read") {
      PCREDENTIALW credential = nullptr;
      if (!CredReadW(target.c_str(), CRED_TYPE_GENERIC, 0, &credential)) {
        if (GetLastError() == ERROR_NOT_FOUND) result->Success();
        else result->Error("unavailable");
        return;
      }
      std::vector<uint8_t> bytes;
      if (credential->CredentialBlobSize > 0) {
        bytes.assign(credential->CredentialBlob,
                     credential->CredentialBlob + credential->CredentialBlobSize);
        SecureZeroMemory(credential->CredentialBlob, credential->CredentialBlobSize);
      }
      CredFree(credential);
      result->Success(EncodableValue(bytes));
      if (!bytes.empty()) SecureZeroMemory(bytes.data(), bytes.size());
    } else if (call.method_name() == "write") {
      const auto value = args->find(EncodableValue("value"));
      const auto* bytes = value == args->end() ? nullptr :
          std::get_if<std::vector<uint8_t>>(&value->second);
      if (!bytes) { result->Error("invalid"); return; }
      if (bytes->size() > CRED_MAX_CREDENTIAL_BLOB_SIZE) { result->Error("too_large"); return; }
      CREDENTIALW credential{};
      credential.Type = CRED_TYPE_GENERIC;
      credential.TargetName = target.data();
      credential.Persist = CRED_PERSIST_LOCAL_MACHINE;
      credential.CredentialBlobSize = static_cast<DWORD>(bytes->size());
      credential.CredentialBlob = const_cast<LPBYTE>(bytes->data());
      if (CredWriteW(&credential, 0)) result->Success();
      else result->Error("unavailable");
    } else if (call.method_name() == "delete") {
      if (CredDeleteW(target.c_str(), CRED_TYPE_GENERIC, 0) || GetLastError() == ERROR_NOT_FOUND)
        result->Success();
      else result->Error("unavailable");
    } else { result->NotImplemented(); }
  });
  return channel;
}
