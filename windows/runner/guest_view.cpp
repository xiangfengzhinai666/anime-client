#include "guest_view.h"

#include <flutter/standard_method_codec.h>
#include <shlobj.h>
#include <wrl.h>
#include <WebView2.h>

#include <algorithm>
#include <string>

using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;
using Value = flutter::EncodableValue;
using Result = flutter::MethodResult<Value>;

namespace {
// The slash after the exact host is mandatory, including after redirects.
// No arbitrary URL handoff, custom protocols, browser credentials or JS bridge.
std::wstring Origin(const std::wstring& url) {
  for (const auto* root : {L"https://www.youtube.com/", L"https://abema.tv/",
                           L"https://www.bilibili.com/"}) {
    if (url.rfind(root, 0) == 0) return root;
  }
  return {};
}

std::wstring ProfileFolder() {
  PWSTR base = nullptr;
  if (FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &base))) {
    return {};
  }
  std::wstring folder(base);
  CoTaskMemFree(base);
  return folder + L"\\anime-client\\GuestWebView";
}
}  // namespace

struct GuestView::Session : public std::enable_shared_from_this<Session> {
  HWND parent;
  std::wstring url;
  std::unique_ptr<Result> pending;
  ComPtr<ICoreWebView2Controller> controller;
  ComPtr<ICoreWebView2> page;

  Session(HWND host, const std::string& link, std::unique_ptr<Result> reply)
      : parent(host), url(link.begin(), link.end()), pending(std::move(reply)) {}

  ~Session() {
    if (controller) controller->Close();
    Finish(false);
  }

  void Finish(bool ok) {
    if (pending) {
      auto reply = std::move(pending);
      reply->Success(Value(ok));
    }
  }

  void Resize() {
    if (!controller) return;
    RECT area{};
    GetClientRect(parent, &area);
    // Match the fixed-height Flutter toolbar, including on DPI changes.
    area.top = std::min<LONG>(area.bottom, MulDiv(56, GetDpiForWindow(parent), 96));
    controller->put_Bounds(area);
    controller->NotifyParentWindowPositionChanged();
  }

  void Start() {
    const auto folder = ProfileFolder();
    if (folder.empty() || Origin(url).empty()) return Finish(false);
    auto ready = Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
        [weak = weak_from_this()](HRESULT hr, ICoreWebView2Environment* env) -> HRESULT {
          if (auto self = weak.lock()) {
            if (FAILED(hr) || !env || FAILED(self->CreateController(env))) {
              self->Finish(false);
            }
          }
          return S_OK;
        });
    if (FAILED(CreateCoreWebView2EnvironmentWithOptions(
            nullptr, folder.c_str(), nullptr, ready.Get()))) {
      Finish(false);
    }
  }

  HRESULT CreateController(ICoreWebView2Environment* env) {
    ComPtr<ICoreWebView2Environment10> modern;
    ComPtr<ICoreWebView2ControllerOptions> options;
    if (FAILED(env->QueryInterface(IID_PPV_ARGS(&modern))) ||
        FAILED(modern->CreateCoreWebView2ControllerOptions(&options)) ||
        FAILED(options->put_IsInPrivateModeEnabled(TRUE))) {
      return E_FAIL;
    }
    auto ready = Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
        [weak = weak_from_this()](HRESULT hr, ICoreWebView2Controller* view) -> HRESULT {
          if (auto self = weak.lock()) {
            if (FAILED(hr) || !view || !self->Configure(view)) self->Finish(false);
          } else if (view) {
            view->Close();
          }
          return S_OK;
        });
    return modern->CreateCoreWebView2ControllerWithOptions(
        parent, options.Get(), ready.Get());
  }

  bool Configure(ICoreWebView2Controller* view) {
    controller = view;
    ComPtr<ICoreWebView2Settings> settings;
    ComPtr<ICoreWebView2_18> modern;
    if (FAILED(view->put_IsVisible(FALSE)) ||
        FAILED(view->get_CoreWebView2(&page)) || FAILED(page.As(&modern)) ||
        FAILED(page->get_Settings(&settings)) ||
        FAILED(settings->put_IsWebMessageEnabled(FALSE)) ||
        FAILED(settings->put_AreHostObjectsAllowed(FALSE)) ||
        FAILED(settings->put_AreDefaultContextMenusEnabled(FALSE))) {
      return false;
    }
    Resize();
    EventRegistrationToken token{};
    auto navigation = Callback<ICoreWebView2NavigationStartingEventHandler>(
        [root = Origin(url)](ICoreWebView2*, ICoreWebView2NavigationStartingEventArgs* e) -> HRESULT {
          LPWSTR uri = nullptr;
          const bool allow = SUCCEEDED(e->get_Uri(&uri)) && uri && Origin(uri) == root;
          CoTaskMemFree(uri);
          return allow ? S_OK : e->put_Cancel(TRUE);
        });
    auto popup = Callback<ICoreWebView2NewWindowRequestedEventHandler>(
        [](ICoreWebView2*, ICoreWebView2NewWindowRequestedEventArgs* e) -> HRESULT {
          return e->put_Handled(TRUE);
        });
    auto download = Callback<ICoreWebView2DownloadStartingEventHandler>(
        [](ICoreWebView2*, ICoreWebView2DownloadStartingEventArgs* e) -> HRESULT {
          return e->put_Cancel(TRUE);
        });
    auto external = Callback<ICoreWebView2LaunchingExternalUriSchemeEventHandler>(
        [](ICoreWebView2*, ICoreWebView2LaunchingExternalUriSchemeEventArgs* e) -> HRESULT {
          return e->put_Cancel(TRUE);
        });
    auto permission = Callback<ICoreWebView2PermissionRequestedEventHandler>(
        [](ICoreWebView2*, ICoreWebView2PermissionRequestedEventArgs* e) -> HRESULT {
          return e->put_State(COREWEBVIEW2_PERMISSION_STATE_DENY);
        });
    auto loaded = Callback<ICoreWebView2NavigationCompletedEventHandler>(
        [weak = weak_from_this()](ICoreWebView2*, ICoreWebView2NavigationCompletedEventArgs* e) -> HRESULT {
          if (auto self = weak.lock(); self && self->pending) {
            BOOL ok = FALSE;
            ComPtr<ICoreWebView2NavigationCompletedEventArgs2> details;
            int status = 0;
            if (SUCCEEDED(e->QueryInterface(IID_PPV_ARGS(&details)))) {
              details->get_HttpStatusCode(&status);
            }
            self->Finish(SUCCEEDED(e->get_IsSuccess(&ok)) && ok && status < 400 &&
                         SUCCEEDED(self->controller->put_IsVisible(TRUE)));
          }
          return S_OK;
        });
    return SUCCEEDED(page->add_NavigationStarting(navigation.Get(), &token)) &&
           SUCCEEDED(page->add_NewWindowRequested(popup.Get(), &token)) &&
           SUCCEEDED(modern->add_DownloadStarting(download.Get(), &token)) &&
           SUCCEEDED(modern->add_LaunchingExternalUriScheme(external.Get(), &token)) &&
           SUCCEEDED(page->add_PermissionRequested(permission.Get(), &token)) &&
           SUCCEEDED(page->add_NavigationCompleted(loaded.Get(), &token)) &&
           SUCCEEDED(page->Navigate(url.c_str()));
  }
};

GuestView::GuestView(flutter::BinaryMessenger* messenger, HWND parent)
    : channel_(messenger, "anime_client/guest", &flutter::StandardMethodCodec::GetInstance()) {
  channel_.SetMethodCallHandler(
      [this, parent](const flutter::MethodCall<Value>& call, std::unique_ptr<Result> result) {
        if (call.method_name() == "close") {
          session_.reset();
          result->Success();
          return;
        }
        if (call.method_name() != "open") return result->NotImplemented();
        const auto* url = std::get_if<std::string>(call.arguments());
        if (!url || url->size() > 2048) return result->Success(Value(false));
        session_ = std::make_shared<Session>(parent, *url, std::move(result));
        session_->Start();
      });
}

GuestView::~GuestView() {
  channel_.SetMethodCallHandler(nullptr);
  session_.reset();
}

void GuestView::Resize() {
  if (session_) session_->Resize();
}
