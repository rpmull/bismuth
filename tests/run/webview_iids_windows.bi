// The WebView2 interface IDs std.webview's Windows backend answers and
// asks for, in registry form, against WebView2.h's (SDK 1.0.2210).
import std.webview;

fn main() {
    print("{webview.IID_ENV_COMPLETED}");
    print("{webview.IID_CONTROLLER_COMPLETED}");
    print("{webview.IID_CONTROLLER2}");
    print("{webview.IID_MESSAGE_RECEIVED}");
    print("{webview.IID_NAVIGATION_STARTING}");
    print("{webview.IID_NAVIGATION_COMPLETED}");
    print("{webview.IID_NEW_WINDOW_REQUESTED}");
    print("{webview.IID_EXECUTE_SCRIPT_COMPLETED}");
    print("{webview.IID_ADD_SCRIPT_COMPLETED}");
}
