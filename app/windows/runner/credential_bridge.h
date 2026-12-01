#ifndef RUNNER_CREDENTIAL_BRIDGE_H_
#define RUNNER_CREDENTIAL_BRIDGE_H_
#include <flutter/method_channel.h>
#include <flutter/encodable_value.h>
#include <memory>

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
CreateCredentialChannel(flutter::BinaryMessenger* messenger);
#endif
