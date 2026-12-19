#include "offline_html_bridge.h"

#include <shlobj.h>
#include <shlwapi.h>
#include <wrl.h>

#include <WebView2.h>
#include <WebView2EnvironmentOptions.h>
#include <flutter/method_result_functions.h>

#include <cstdint>
#include <limits>
#include <regex>
#include <string>
#include <unordered_map>
#include <vector>

#include "utils.h"

namespace {
using flutter::EncodableMap;
using flutter::EncodableValue;
using flutter::MethodChannel;
using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Make;

template <class T>
const T* Value(const EncodableMap* map, const char* key) {
  if (!map) return nullptr;
  auto it = map->find(EncodableValue(key));
  return it == map->end() ? nullptr : std::get_if<T>(&it->second);
}

std::wstring Wide(const std::string& input) {
  if (input.empty()) return {};
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
      input.c_str(), -1, nullptr, 0);
  if (!length) return {};
  std::wstring output(static_cast<size_t>(length), L'\0');
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, input.c_str(), -1,
      output.data(), length);
  output.pop_back();
  return output;
}

template <class A>
std::wstring Uri(A* args) {
  LPWSTR uri = nullptr;
  if (!args || FAILED(args->get_Uri(&uri)) || !uri) return {};
  std::wstring value(uri);
  CoTaskMemFree(uri);
  return value;
}

std::wstring ProfileDirectory() {
  LPWSTR base = nullptr;
  if (FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &base)) ||
      !base) {
    return {};
  }
  std::wstring path(base);
  CoTaskMemFree(base);
  return path + L"\\StarMD\\OfflineHtmlBrowser";
}

class Browser : public std::enable_shared_from_this<Browser> {
 public:
  Browser(flutter::BinaryMessenger* messenger, std::string id,
          std::wstring url, HWND owner, HWND flutter_view)
      : id_(std::move(id)), url_(std::move(url)),
        channel_(messenger, "starmd/offline-html/" + id_,
                 &flutter::StandardMethodCodec::GetInstance()),
        flutter_view_(flutter_view) {
    window_ = CreateWindowExW(0, L"STATIC", L"",
        WS_CHILD | WS_CLIPSIBLINGS | WS_CLIPCHILDREN, 0, 0, 0, 0,
        owner, nullptr, GetModuleHandleW(nullptr), nullptr);
  }

  ~Browser() { Close(); }

  bool Bounds(const EncodableMap* args) {
    auto x = Value<int32_t>(args, "left");
    auto y = Value<int32_t>(args, "top");
    auto width = Value<int32_t>(args, "width");
    auto height = Value<int32_t>(args, "height");
    if (!window_ || !x || !y || !width || !height || *width < 1 || *height < 1) {
      return false;
    }
    if (!SetWindowPos(window_, HWND_TOP, *x, *y, *width, *height, SWP_NOACTIVATE)) {
      return false;
    }
    // Keep the HTML viewport at its laid-out size; clip only the host HWND.
    // Resizing WebView to the visible intersection would reflow the page on
    // every scroll and expose pixels outside the Markdown editor.
    const auto clip = Value<EncodableMap>(args, "clip");
    if (clip) {
      const auto left = Value<int32_t>(clip, "left");
      const auto top = Value<int32_t>(clip, "top");
      const auto right = Value<int32_t>(clip, "right");
      const auto bottom = Value<int32_t>(clip, "bottom");
      if (!left || !top || !right || !bottom) return false;
      HRGN region = CreateRectRgn(*left, *top, *right, *bottom);
      if (!region) return false;
      if (!SetWindowRgn(window_, region, TRUE)) {
        DeleteObject(region);
        return false;
      }
    } else if (!SetWindowRgn(window_, nullptr, TRUE)) {
      // The same HWND can move from a clipped editor slot to the full view.
      return false;
    }
    if (!visible_) ShowWindow(window_, SW_SHOWNA);
    visible_ = true;
    return !controller_ || UpdateBounds();
  }

  void Hide() {
    visible_ = false;
    if (!window_) return;
    const auto focus = GetFocus();
    if (focus == window_ || IsChild(window_, focus)) {
      SetFocus(flutter_view_);
    }
    ShowWindow(window_, SW_HIDE);
  }

  bool Start() {
    auto profile = ProfileDirectory();
    if (!window_ || profile.empty()) return false;
    auto options = Make<CoreWebView2EnvironmentOptions>();
    if (!options || FAILED(options->put_AllowSingleSignOnUsingOSPrimaryAccount(FALSE)) ||
        FAILED(options->put_AdditionalBrowserArguments(
            L"--disable-background-networking --disable-quic "
            L"--proxy-server=http://offline-proxy.starmd.invalid:9 --proxy-bypass-list=<-loopback> "
            L"--host-resolver-rules=\"MAP * ~NOTFOUND\" "
            L"--force-webrtc-ip-handling-policy=disable_non_proxied_udp"))) {
      return false;
    }
    auto weak = weak_from_this();
    return SUCCEEDED(CreateCoreWebView2EnvironmentWithOptions(
        nullptr, profile.c_str(), options.Get(),
        Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
            [weak](HRESULT hr, ICoreWebView2Environment* environment) {
              if (auto self = weak.lock()) {
                if (FAILED(hr) || !environment || !self->StartController(environment)) {
                  self->Fail();
                }
              }
              return S_OK;
            }).Get()));
  }

  void Close() {
    if (controller_) {
      controller_->Close();
      controller_.Reset();
    }
    core_.Reset();
    environment_.Reset();
    if (window_) {
      DestroyWindow(window_);
      window_ = nullptr;
    }
  }

 private:
  bool StartController(ICoreWebView2Environment* environment) {
    if (!window_) return false;
    // WebView2 initializes its child surface against the current parent.
    // The parent must already be sized and visible when creating the controller.
    if (visible_) ShowWindow(window_, SW_SHOWNA);
    environment_ = environment;
    ComPtr<ICoreWebView2Environment10> options_environment;
    ComPtr<ICoreWebView2ControllerOptions> options;
    if (FAILED(environment_.As(&options_environment)) ||
        FAILED(options_environment->CreateCoreWebView2ControllerOptions(&options)) ||
        FAILED(options->put_IsInPrivateModeEnabled(TRUE))) {
      return false;
    }
    auto weak = weak_from_this();
    return SUCCEEDED(options_environment->CreateCoreWebView2ControllerWithOptions(
        window_, options.Get(),
        Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
            [weak](HRESULT result, ICoreWebView2Controller* controller) {
              if (auto self = weak.lock()) {
                if (FAILED(result) || !controller || !self->Configure(controller)) {
                  self->Fail();
                }
              } else if (controller) {
                controller->Close();
              }
              return S_OK;
            }).Get()));
  }

  bool Configure(ICoreWebView2Controller* controller) {
    if (!window_) {
      controller->Close();
      return false;
    }
    controller_ = controller;
    ComPtr<ICoreWebView2Controller4> drag;
    ComPtr<ICoreWebView2Settings> settings;
    ComPtr<ICoreWebView2Settings3> shortcuts;
    ComPtr<ICoreWebView2Settings4> forms;
    ComPtr<ICoreWebView2_4> downloads;
    ComPtr<ICoreWebView2_22> resources;
    if (FAILED(controller_.As(&drag)) ||
        FAILED(drag->put_AllowExternalDrop(FALSE)) ||
        FAILED(controller->get_CoreWebView2(&core_)) ||
        FAILED(core_->get_Settings(&settings)) ||
        FAILED(settings.As(&shortcuts)) || FAILED(settings.As(&forms)) ||
        FAILED(core_.As(&downloads)) || FAILED(core_.As(&resources)) ||
        FAILED(settings->put_IsWebMessageEnabled(FALSE)) ||
        FAILED(settings->put_AreHostObjectsAllowed(FALSE)) ||
        FAILED(settings->put_AreDevToolsEnabled(FALSE)) ||
        FAILED(settings->put_AreDefaultContextMenusEnabled(FALSE)) ||
        FAILED(settings->put_AreDefaultScriptDialogsEnabled(FALSE)) ||
        FAILED(shortcuts->put_AreBrowserAcceleratorKeysEnabled(FALSE)) ||
        FAILED(forms->put_IsGeneralAutofillEnabled(FALSE)) ||
        FAILED(forms->put_IsPasswordAutosaveEnabled(FALSE))) {
      return false;
    }

    EventRegistrationToken token{};
    auto weak = weak_from_this();
    if (FAILED(core_->add_NavigationStarting(
            Callback<ICoreWebView2NavigationStartingEventHandler>(
                [weak](ICoreWebView2*, ICoreWebView2NavigationStartingEventArgs* e) {
                  auto self = weak.lock();
                  if (self && !self->navigated_ && Uri(e) == self->url_ &&
                      SUCCEEDED(e->get_NavigationId(&self->navigation_))) {
                    self->navigated_ = true;
                  } else {
                    e->put_Cancel(TRUE);
                    if (self) self->Notify("blocked");
                  }
                  return S_OK;
                }).Get(), &token)) ||
        FAILED(core_->add_FrameNavigationStarting(
            Callback<ICoreWebView2NavigationStartingEventHandler>(
                [weak](ICoreWebView2*, ICoreWebView2NavigationStartingEventArgs* e) {
                  e->put_Cancel(TRUE);
                  if (auto self = weak.lock()) self->Notify("blocked");
                  return S_OK;
                }).Get(), &token)) ||
        FAILED(core_->add_NewWindowRequested(
            Callback<ICoreWebView2NewWindowRequestedEventHandler>(
                [weak](ICoreWebView2*, ICoreWebView2NewWindowRequestedEventArgs* e) {
                  e->put_Handled(TRUE);
                  if (auto self = weak.lock()) self->Notify("blocked");
                  return S_OK;
                }).Get(), &token)) ||
        FAILED(core_->add_PermissionRequested(
            Callback<ICoreWebView2PermissionRequestedEventHandler>(
                [](ICoreWebView2*, ICoreWebView2PermissionRequestedEventArgs* e) {
                  e->put_State(COREWEBVIEW2_PERMISSION_STATE_DENY);
                  return S_OK;
                }).Get(), &token)) ||
        FAILED(downloads->add_DownloadStarting(
            Callback<ICoreWebView2DownloadStartingEventHandler>(
                [weak](ICoreWebView2*, ICoreWebView2DownloadStartingEventArgs* e) {
                  e->put_Cancel(TRUE);
                  if (auto self = weak.lock()) self->Notify("blocked");
                  return S_OK;
                }).Get(), &token)) ||
        FAILED(resources->AddWebResourceRequestedFilterWithRequestSourceKinds(
            L"*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL,
            COREWEBVIEW2_WEB_RESOURCE_REQUEST_SOURCE_KINDS_ALL)) ||
        FAILED(core_->add_WebResourceRequested(
            Callback<ICoreWebView2WebResourceRequestedEventHandler>(
                [weak](ICoreWebView2*, ICoreWebView2WebResourceRequestedEventArgs* e) {
                  if (auto self = weak.lock()) self->HandleRequest(e);
                  return S_OK;
                }).Get(), &token)) ||
        FAILED(core_->add_NavigationCompleted(
            Callback<ICoreWebView2NavigationCompletedEventHandler>(
                [weak](ICoreWebView2*, ICoreWebView2NavigationCompletedEventArgs* e) {
                  if (auto self = weak.lock()) {
                    UINT64 id = 0;
                    BOOL success = FALSE;
                    if (self->controller_ && SUCCEEDED(e->get_NavigationId(&id)) &&
                        id == self->navigation_) {
                      if (SUCCEEDED(e->get_IsSuccess(&success)) && success &&
                          self->loaded_document_ && self->UpdateBounds() &&
                          SUCCEEDED(self->controller_->put_IsVisible(TRUE))) {
                        self->Notify("ready");
                      } else {
                        self->Fail();
                      }
                    }
                  }
                  return S_OK;
                }).Get(), &token)) ||
        FAILED(core_->add_ProcessFailed(
            Callback<ICoreWebView2ProcessFailedEventHandler>(
                [weak](ICoreWebView2*, ICoreWebView2ProcessFailedEventArgs*) {
                  if (auto self = weak.lock()) self->Notify("failed");
                  return S_OK;
                }).Get(), &token))) {
      return false;
    }
    return UpdateBounds() && ObservePolicyAndNavigate();
  }

  bool ObservePolicyAndNavigate() {
    // Browser-generated CSP events, not webpage messages. Do not read,
    // forward or log the blocked URL or expose any browser methods to the page.
    ComPtr<ICoreWebView2DevToolsProtocolEventReceiver> receiver;
    EventRegistrationToken token{};
    auto weak = weak_from_this();
    if (FAILED(core_->GetDevToolsProtocolEventReceiver(
            L"Audits.issueAdded", &receiver)) ||
        FAILED(receiver->add_DevToolsProtocolEventReceived(
            Callback<ICoreWebView2DevToolsProtocolEventReceivedEventHandler>(
                [weak](ICoreWebView2*,
                       ICoreWebView2DevToolsProtocolEventReceivedEventArgs* args) {
                  auto self = weak.lock();
                  if (!self || !self->window_ || self->policy_block_reported_) {
                    return S_OK;
                  }
                  LPWSTR raw = nullptr;
                  if (SUCCEEDED(args->get_ParameterObjectAsJson(&raw)) && raw) {
                    static const std::wregex url_violation(
                        LR"re("contentSecurityPolicyViolationType"\s*:\s*"kURLViolation")re");
                    static const std::wregex enforced(
                        LR"re("isReportOnly"\s*:\s*false\b)re");
                    const bool blocked = std::regex_search(raw, url_violation) &&
                                         std::regex_search(raw, enforced);
                    CoTaskMemFree(raw);
                    if (blocked) {
                      self->policy_block_reported_ = true;
                      self->Notify("blocked");
                    }
                  }
                  return S_OK;
                }).Get(), &token))) {
      return false;
    }
    return SUCCEEDED(core_->CallDevToolsProtocolMethod(
        L"Audits.enable", L"{}",
        Callback<ICoreWebView2CallDevToolsProtocolMethodCompletedHandler>(
            [weak](HRESULT result, LPCWSTR) {
              if (auto self = weak.lock(); self && self->window_ &&
                  (FAILED(result) || FAILED(self->core_->Navigate(self->url_.c_str())))) {
                self->Fail();
              }
              return S_OK;
            }).Get()));
  }

  bool UpdateBounds() {
    RECT area{};
    return GetClientRect(window_, &area) &&
           SUCCEEDED(controller_->put_Bounds(area)) &&
           SUCCEEDED(controller_->NotifyParentWindowPositionChanged());
  }

  void Notify(const char* method) {
    channel_.InvokeMethod(method, nullptr);
  }

  void Fail() {
    if (window_) ShowWindow(window_, SW_HIDE);
    Notify("failed");
  }

  static void Respond(ICoreWebView2Environment* env,
                      ICoreWebView2WebResourceRequestedEventArgs* args,
                      const EncodableValue* response) {
    const auto* map = response ? std::get_if<EncodableMap>(response) : nullptr;
    auto* status = Value<int32_t>(map, "status");
    auto* type = Value<std::string>(map, "type");
    auto* data = Value<std::vector<uint8_t>>(map, "bytes");
    auto* headers = Value<EncodableMap>(map, "headers");
    std::wstring head = L"Cache-Control: no-store\r\n";
    ComPtr<IStream> body;
    int code = 403;
    if (status && type && data && headers &&
        data->size() <= (std::numeric_limits<UINT>::max)()) {
      code = *status;
      head = L"Content-Type: " + Wide(*type);
      if (type->rfind("text/", 0) == 0) head += L"; charset=utf-8";
      head += L"\r\n";
      for (auto& [k, v] : *headers) {
        const auto* name = std::get_if<std::string>(&k);
        const auto* value = std::get_if<std::string>(&v);
        if (name && value) head += Wide(*name + ": " + *value + "\r\n");
      }
      if (!data->empty()) {
        body.Attach(SHCreateMemStream(data->data(), static_cast<UINT>(data->size())));
        if (!body) code = 500;
      }
    }
    ComPtr<ICoreWebView2WebResourceResponse> result;
    if (SUCCEEDED(env->CreateWebResourceResponse(
            body.Get(), code, code == 200 ? L"OK" : L"Unavailable",
            head.c_str(), &result))) {
      args->put_Response(result.Get());
    }
  }

  void HandleRequest(ICoreWebView2WebResourceRequestedEventArgs* args) {
    ComPtr<ICoreWebView2WebResourceRequest> request;
    COREWEBVIEW2_WEB_RESOURCE_CONTEXT context = COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL;
    if (FAILED(args->get_Request(&request)) || !request ||
        FAILED(args->get_ResourceContext(&context))) {
      Respond(environment_.Get(), args, nullptr);
      return;
    }
    LPWSTR method = nullptr;
    if (FAILED(request->get_Method(&method)) || !method) {
      Respond(environment_.Get(), args, nullptr);
      return;
    }
    auto url = Uri(request.Get());
    const bool document = context == COREWEBVIEW2_WEB_RESOURCE_CONTEXT_DOCUMENT;
    const bool accepted = std::wstring(method) == L"GET" &&
        (document ? url == url_ : url.rfind(L"https://" + Wide(id_) + L"/", 0) == 0);
    CoTaskMemFree(method);
    ComPtr<ICoreWebView2Deferral> deferral;
    if (!accepted || FAILED(args->GetDeferral(&deferral))) {
      Respond(environment_.Get(), args, nullptr);
      Notify("blocked");
      return;
    }
    auto input = EncodableValue(EncodableMap{
        {EncodableValue("url"), EncodableValue(Utf8FromUtf16(url.c_str()))},
        {EncodableValue("method"), EncodableValue("GET")},
        {EncodableValue("document"), EncodableValue(document)}});
    auto finish = [weak = weak_from_this(), deferral,
                   event = ComPtr<ICoreWebView2WebResourceRequestedEventArgs>(args),
                   env = environment_, document](const EncodableValue* result) {
      auto self = weak.lock();
      Respond(env.Get(), event.Get(), self && self->window_ ? result : nullptr);
      if (self && document) {
        const auto* map = result ? std::get_if<EncodableMap>(result) : nullptr;
        const auto* status = Value<int32_t>(map, "status");
        self->loaded_document_ = status && *status == 200;
      }
      deferral->Complete();
    };
    channel_.InvokeMethod("request", std::make_unique<EncodableValue>(std::move(input)),
        std::make_unique<flutter::MethodResultFunctions<EncodableValue>>(
            finish,
            [finish](const std::string&, const std::string&, const EncodableValue*) {
              finish(nullptr);
            },
            [finish]() { finish(nullptr); }));
  }

  std::string id_;
  std::wstring url_;
  MethodChannel<EncodableValue> channel_;
  const HWND flutter_view_;
  HWND window_ = nullptr;
  bool visible_ = false;
  UINT64 navigation_ = 0;
  bool navigated_ = false;
  bool loaded_document_ = false;
  bool policy_block_reported_ = false;
  ComPtr<ICoreWebView2Environment> environment_;
  ComPtr<ICoreWebView2Controller> controller_;
  ComPtr<ICoreWebView2> core_;
};
}  // namespace

std::unique_ptr<MethodChannel<EncodableValue>>
CreateOfflineHtmlChannel(flutter::BinaryMessenger* messenger, HWND owner,
                         HWND flutter_view) {
  auto channel = std::make_unique<MethodChannel<EncodableValue>>(
      messenger, "starmd/offline-html", &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler([messenger, owner, flutter_view, browsers = std::unordered_map<std::string, std::shared_ptr<Browser>>{}](
      const auto& call, auto result) mutable {
    auto map = std::get_if<EncodableMap>(call.arguments());
    auto id = Value<std::string>(map, "id");
    if (!id || id->size() != 55 || id->rfind("preview-", 0) != 0 ||
        id->substr(40) != ".starmd.invalid" ||
        id->find_first_not_of("0123456789abcdef", 8) != 40) {
      result->Error("invalid_session");
      return;
    }
    auto existing = browsers.find(*id);
    if (call.method_name() == "open") {
      auto url = Value<std::string>(map, "url");
      if (existing != browsers.end() || !url || url->rfind("https://" + *id + "/project/", 0) != 0) {
        result->Error("invalid_session");
        return;
      }
      auto browser = std::make_shared<Browser>(messenger, *id, Wide(*url), owner,
                                               flutter_view);
      if (!browser->Bounds(map) || !browser->Start()) {
        result->Error("offline_browser_unavailable");
        return;
      }
      browsers.emplace(*id, std::move(browser));
      result->Success();
    } else if (call.method_name() == "resize") {
      if (existing != browsers.end() && existing->second->Bounds(map)) {
        result->Success();
      } else {
        result->Error("invalid_bounds");
      }
    } else if (call.method_name() == "hide") {
      if (existing != browsers.end()) existing->second->Hide();
      result->Success();
    } else if (call.method_name() == "close") {
      if (existing != browsers.end()) browsers.erase(existing);
      result->Success();
    } else {
      result->NotImplemented();
    }
  });
  return channel;
}
