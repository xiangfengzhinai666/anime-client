#pragma once

#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>

// Only one in-app platform page is visible at a time. All operations occur
// on the runner thread, including the asynchronous WebView2 callbacks.
class GuestView {
 public:
  GuestView(flutter::BinaryMessenger* messenger, HWND parent);
  ~GuestView();
  void Resize();

 private:
  struct Session;
  std::shared_ptr<Session> session_;
  flutter::MethodChannel<flutter::EncodableValue> channel_;
};
