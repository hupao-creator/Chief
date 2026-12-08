"""LLDB command for inspecting one real NSHostingView constraints warning on an arm64 development build."""
import json

import lldb


def hosting_path(frame, receiver, swift_self):
    # Only enumerate children of the known live NSView argument from our own
    # call frame. Compare the system register numerically before messaging the
    # matched object. The register itself is never dereferenced.
    expression = """
    ({
        struct ChiefCaptureNode { __unsafe_unretained NSView *nodeView; unsigned long long nodePath; };
        ChiefCaptureNode chiefCaptureNodes[256] = {{(NSView *)RECEIVER, 1}};
        int chiefCaptureCount = 1;
        unsigned long long chiefCaptureFound = 0;
        for (int i = 0; i < chiefCaptureCount && !chiefCaptureFound; ++i) {
            ChiefCaptureNode n = chiefCaptureNodes[i];
            if ((unsigned long long)(__bridge void *)n.nodeView == EXPECTED) {
                for (Class c = n.nodeView.class; c; c = class_getSuperclass(c)) {
                    if ([NSStringFromClass(c) containsString:@"13NSHostingView"] ||
                        [NSStringFromClass(c) containsString:@"NSHostingView<"] ||
                        [NSStringFromClass(c) isEqualToString:@"NSHostingView"]) {
                        chiefCaptureFound = n.nodePath; break;
                    }
                }
                break;
            }
            if (n.nodePath > (~0ULL >> 6)) continue;
            NSArray *children = n.nodeView.subviews;
            for (unsigned j = 0; j < [children count] && j < 63 && chiefCaptureCount < 256; ++j) {
                chiefCaptureNodes[chiefCaptureCount++] = {(NSView *)children[j], (n.nodePath << 6) | (j + 1)};
            }
        }
        chiefCaptureFound;
    })
    """.replace("RECEIVER", hex(receiver) + "ULL").replace("EXPECTED", hex(swift_self) + "ULL")
    options = lldb.SBExpressionOptions()
    options.SetLanguage(lldb.eLanguageTypeObjC_plus_plus)
    options.SetIgnoreBreakpoints(True)
    options.SetTimeoutInMicroSeconds(5_000_000)
    frame.EvaluateExpression("@import AppKit;", options)
    value = frame.EvaluateExpression(expression, options)
    if value.GetError().Fail():
        return None
    encoded = value.GetValueAsUnsigned()
    components = []
    while encoded > 1:
        components.append(str((encoded & 63) - 1))
        encoded >>= 6
    return ".".join(["0", *reversed(components)]) if encoded == 1 else None


def stop_on_host_warning(frame, location, _internal):
    thread = frame.GetThread()
    frames = list(thread)
    names = [f.GetFunctionName() or "" for f in frames]
    if not any("NSHostingView.checkForReentrantLayout" in name for name in names[1:4]):
        return False
    # Disable immediately, even when this OS/build exposes no reliable witness.
    # The operator can inspect the paused stack or explicitly arm another visit.
    location.GetBreakpoint().SetEnabled(False)
    target = thread.GetProcess().GetTarget()
    result = {"kind": "hosting-layout-reentry", "pid": thread.GetProcess().GetProcessID(),
              "thread": thread.GetThreadID(), "status": "unavailable"}
    callback = next((f for f in frames[1:5] if "NSHostingView._willUpdateConstraintsForSubtree" in
                     (f.GetFunctionName() or "") and "@objc" not in (f.GetFunctionName() or "")), None)
    check = next(f for f in frames[1:4] if "NSHostingView.checkForReentrantLayout" in (f.GetFunctionName() or ""))
    own = next((f for f in frames if f.GetFunctionName() == "callOriginal" and
                f.GetModule().GetFileSpec() == target.GetExecutable()), None)
    if not own or not callback:
        result["reason"] = "missing synchronous Chief constraints frame or SwiftUI callback"
    else:
        receiver = own.FindVariable("view").GetValueAsUnsigned()
        registers = [f.FindRegister("x20").GetValueAsUnsigned() for f in (check, callback)]
        if receiver and registers[0] and registers[0] == registers[1]:
            path = hosting_path(own, receiver, registers[0])
            if path:
                result.update(status="matchedLiveHost", hostPath=path)
            else:
                result["reason"] = "no validated NSHostingView in bounded live subtree"
        else:
            result["reason"] = "receiver variable or matching Swift self registers unavailable"
    print(json.dumps(result, sort_keys=True), flush=True)
    return True


def arm(debugger, command, result, _internal):
    target = debugger.GetSelectedTarget()
    if command.strip() or not target.IsValid() or not (target.GetTriple() or "").startswith("arm64"):
        result.SetError("Select an arm64 Chief development executable with debug symbols and run chief-layout-capture.")
        return
    breakpoint = target.BreakpointCreateByRegex(r"Log\.externalWarning", "SwiftUICore")
    if not breakpoint.IsValid():
        result.SetError("Could not create the SwiftUI warning breakpoint on this SDK.")
        return
    breakpoint.SetScriptCallbackFunction(__name__ + ".stop_on_host_warning")
    result.PutCString(f"Armed breakpoint {breakpoint.GetID()}; it stops at the first hosting reentry warning.")


def __lldb_init_module(debugger, _internal):
    debugger.HandleCommand(f"command script add -f {__name__}.arm chief-layout-capture")
