#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <cstring>
#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"

namespace {

// One clipboard format holding `size` bytes. The clipboard must be open and ours.
bool PutFormat(UINT format, const void* data, size_t size) {
  if (format == 0) {
    return false;
  }
  HGLOBAL block = ::GlobalAlloc(GMEM_MOVEABLE, size);
  if (block == nullptr) {
    return false;
  }
  void* to = ::GlobalLock(block);
  if (to == nullptr) {
    ::GlobalFree(block);
    return false;
  }
  std::memcpy(to, data, size);
  ::GlobalUnlock(block);
  if (::SetClipboardData(format, block) == nullptr) {
    ::GlobalFree(block);
    return false;
  }
  return true;  // the clipboard owns the block now
}

// A copied password, one-time code or the 24 words: on the clipboard, but not in its
// history (Win+V), not sent to other devices, and not for clipboard managers that respect
// the request. The three marks go on before the text, so nothing ever sees it without them.
bool CopySecret(HWND window, const std::string& text) {
  const int length = ::MultiByteToWideChar(
      CP_UTF8, 0, text.data(), static_cast<int>(text.size()), nullptr, 0);
  if (length <= 0) {
    return false;
  }
  std::wstring wide(length, L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                        wide.data(), length);

  // Another program may hold it for a moment.
  bool open = ::OpenClipboard(window) != FALSE;
  for (int i = 0; i < 5 && !open; i++) {
    ::Sleep(10);
    open = ::OpenClipboard(window) != FALSE;
  }
  bool done = false;
  if (open) {
    const DWORD no = 0;
    done = ::EmptyClipboard() != FALSE &&
           PutFormat(::RegisterClipboardFormatW(
                         L"ExcludeClipboardContentFromMonitorProcessing"),
                     &no, sizeof(no)) &&
           PutFormat(::RegisterClipboardFormatW(L"CanIncludeInClipboardHistory"),
                     &no, sizeof(no)) &&
           PutFormat(::RegisterClipboardFormatW(L"CanUploadToCloudClipboard"),
                     &no, sizeof(no)) &&
           PutFormat(CF_UNICODETEXT, wide.c_str(),
                     (wide.size() + 1) * sizeof(wchar_t));
    ::CloseClipboard();
  }
  ::SecureZeroMemory(wide.data(), wide.size() * sizeof(wchar_t));
  return done;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  clipboard_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "cozysafe/clipboard",
      &flutter::StandardMethodCodec::GetInstance());
  clipboard_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
        if (call.method_name() != "copySecret" || args == nullptr) {
          result->NotImplemented();
          return;
        }
        const auto found = args->find(flutter::EncodableValue("text"));
        const auto* text = found == args->end()
                               ? nullptr
                               : std::get_if<std::string>(&found->second);
        result->Success(flutter::EncodableValue(
            text != nullptr && CopySecret(GetHandle(), *text)));
      });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  clipboard_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
