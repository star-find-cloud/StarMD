#ifndef RUNNER_OFFLINE_HTML_BRIDGE_H_
#define RUNNER_OFFLINE_HTML_BRIDGE_H_

#include <windows.h>

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <memory>

// Hosts a browser surface in the StarMD window. Only the host-side Flutter
// channel may resolve resource bytes; script messaging is disabled in WebView2.
std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
CreateOfflineHtmlChannel(flutter::BinaryMessenger* messenger, HWND owner,
                         HWND flutter_view);

#endif  // RUNNER_OFFLINE_HTML_BRIDGE_H_
