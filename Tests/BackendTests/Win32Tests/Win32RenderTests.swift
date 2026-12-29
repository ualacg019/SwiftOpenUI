import XCTest
@testable import SwiftOpenUI
@testable import BackendWin32
import WinSDK
import CWin32
import CWin32Bridge
import Foundation
import Observation

// MARK: - Test harness

/// Hidden top-level window used as parent for test HWNDs.
/// Created once per test suite; child windows are destroyed between tests.
private var testWindow: HWND!
private var testHInstance: HINSTANCE!

private let testClassName: [WCHAR] = Array("SwiftUITestWindow".utf16) + [0]
private var testClassRegistered = false

private func ensureTestWindow() {
    guard testWindow == nil else { return }
    testHInstance = GetModuleHandleW(nil)!

    if !testClassRegistered {
        testClassRegistered = true
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.lpfnWndProc = DefWindowProcW
        wc.hInstance = testHInstance
        wc.hbrBackground = GetSysColorBrush(COLOR_WINDOW)
        testClassName.withUnsafeBufferPointer { ptr in
            wc.lpszClassName = ptr.baseAddress!
            RegisterClassExW(&wc)
        }
    }

    testWindow = testClassName.withUnsafeBufferPointer { ptr in
        CreateWindowExW(
            0, ptr.baseAddress!, nil,
            DWORD(WS_OVERLAPPEDWINDOW),
            0, 0, 400, 300,
            nil, nil, testHInstance, nil
        )
    }
}

private func testContext() -> RenderContext {
    ensureTestWindow()
    return RenderContext(parent: testWindow, hInstance: testHInstance)
}

/// Destroy all child windows of the test parent between tests.
private func cleanupChildren() {
    guard let parent = testWindow else { return }
    if let sheet = win32ActiveSheetWindow(for: parent) {
        DestroyWindow(sheet)
    }
    while let child = GetWindow(parent, UINT(GW_CHILD)) {
        DestroyWindow(child)
    }
}

private func className(of hwnd: HWND) -> String {
    let buffer = UnsafeMutablePointer<WCHAR>.allocate(capacity: 64)
    defer { buffer.deallocate() }
    let length = GetClassNameW(hwnd, buffer, 64)
    guard length > 0 else { return "" }
    return String(decodingCString: buffer, as: UTF16.self)
}

private func windowText(of hwnd: HWND?) -> String {
    guard let hwnd else { return "" }
    let buffer = UnsafeMutablePointer<WCHAR>.allocate(capacity: 256)
    defer { buffer.deallocate() }
    GetWindowTextW(hwnd, buffer, 256)
    return String(decodingCString: buffer, as: UTF16.self)
}

private final class DelayedEnvironmentModel {
    var count: Int

    init(count: Int = 0) {
        self.count = count
    }
}

private struct DelayedEnvironmentButtonView: View {
    @Environment(DelayedEnvironmentModel.self) var model

    var body: some View {
        Button("Increment") { model.count += 1 }
    }
}

private struct DelayedEnvironmentDestinationView: View {
    @Environment(DelayedEnvironmentModel.self) var model

    var body: some View {
        Text("Destination Count: \(model.count)")
    }
}

private struct DelayedEnvironmentMenuHostView: View {
    @Environment(DelayedEnvironmentModel.self) var model

    var body: some View {
        Menu("Actions") {
            Button("Increment") { model.count += 1 }
        }
    }
}

private struct DelayedEnvironmentOnAppearView: View {
    @Environment(DelayedEnvironmentModel.self) var model

    var body: some View {
        Text("appear").onAppear { model.count += 1 }
    }
}

private struct DelayedEnvironmentOnDisappearView: View {
    @Environment(DelayedEnvironmentModel.self) var model

    var body: some View {
        Text("disappear").onDisappear { model.count += 1 }
    }
}

private struct DelayedEnvironmentDisclosureGroupView: View {
    @Environment(DelayedEnvironmentModel.self) var model

    var body: some View {
        DisclosureGroup(
            "Toggle",
            isExpanded: Binding(
                get: { false },
                set: { _ in model.count += 1 }
            )
        ) {
            Text("Hidden")
        }
    }
}

private struct DelayedEnvironmentTapGestureView: View {
    @Environment(DelayedEnvironmentModel.self) var model

    var body: some View {
        Text("Tap").onTapGesture { model.count += 1 }
    }
}

private struct DelayedEnvironmentLongPressGestureView: View {
    @Environment(DelayedEnvironmentModel.self) var model

    var body: some View {
        Text("Hold").onLongPressGesture(minimumDuration: 0) { model.count += 1 }
    }
}

private struct DelayedEnvironmentDragChangedView: View {
    @Environment(DelayedEnvironmentModel.self) var model

    var body: some View {
        Text("Drag").onDrag(onChanged: { _ in model.count += 1 }, onEnded: nil)
    }
}

private struct DelayedEnvironmentDragEndedView: View {
    @Environment(DelayedEnvironmentModel.self) var model

    var body: some View {
        Text("Drag").onDrag(onChanged: nil, onEnded: { _ in model.count += 1 })
    }
}

// MARK: - Tests

final class Win32RenderTests: XCTestCase {

    private struct TestSheetItem: Identifiable, Equatable {
        let id: Int
        let title: String
    }

    override func tearDown() {
        super.tearDown()
        cleanupChildren()
    }

    // MARK: - HWND creation

    func testTextCreatesHWND() {
        let ctx = testContext()
        let hwnd = winRenderView(Text("Hello"), in: ctx)
        XCTAssertNotNil(hwnd)

        // Verify the text is set on the HWND
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: 64)
        defer { buf.deallocate() }
        GetWindowTextW(hwnd!, buf, 64)
        let text = String(decodingCString: buf, as: UTF16.self)
        XCTAssertEqual(text, "Hello")
    }

    func testDescribeTextNode() {
        let node = winDescribeView(Text("Hello"))
        XCTAssertEqual(node.kind, .text)
        XCTAssertEqual(node.typeName, "Text")
        XCTAssertEqual(node.props, .text(Win32TextDescriptor(content: "Hello")))
        XCTAssertTrue(node.children.isEmpty)
    }

    func testDescribeColorNode() {
        let node = winDescribeView(Color(red: 0.25, green: 0.5, blue: 0.75, opacity: 0.8))
        XCTAssertEqual(node.kind, .color)
        XCTAssertEqual(
            node.props,
            .color(Win32ColorDescriptor(red: 0.25, green: 0.5, blue: 0.75, opacity: 0.8))
        )
        XCTAssertTrue(node.children.isEmpty)
    }

    func testDescribeSliderNode() {
        let binding = Binding<Double>(
            get: { 42.0 },
            set: { _ in }
        )
        let node = winDescribeView(Slider(value: binding, in: 0...255, step: 5))
        XCTAssertEqual(node.kind, .slider)
        XCTAssertEqual(
            node.props,
            .slider(Win32SliderDescriptor(value: 42.0, range: 0...255, step: 5))
        )
        XCTAssertTrue(node.children.isEmpty)
    }

    func testDescribeFontModifiedView() {
        let node = winDescribeView(Text("Hello").font(.headline))
        XCTAssertEqual(node.kind, .font)
        XCTAssertEqual(node.props, .font(Win32FontDescriptor(font: .headline)))
        XCTAssertEqual(node.children.count, 1)
        XCTAssertEqual(node.children[0].kind, .text)
    }

    func testDescribeDivider() {
        let node = winDescribeView(Divider())
        XCTAssertEqual(node.kind, .divider)
        XCTAssertTrue(node.children.isEmpty)
    }

    func testDescribeSpacer() {
        let node = winDescribeView(Spacer())
        XCTAssertEqual(node.kind, .spacer)
        XCTAssertTrue(node.children.isEmpty)
    }

    func testWin32ExtractTitleRecursesThroughWrappedNavigationContent() {
        let view = VStack {
            Text("Hello")
        }
        .padding()
        .navigationTitle("Navigation")
        .navigationDestination(for: String.self) { value in
            Text(value)
        }

        XCTAssertEqual(win32ExtractTitle(from: view), "Navigation")
    }

    func testFontChangeRejectsNarrowPath() {
        let oldDesc = winDescribeView(Text("Hi").font(.body))
        let newDesc = winDescribeView(Text("Hi").font(.headline))
        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDesc))
        let plan = winPlanDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDesc))
        // fontStyle is recognized but NOT eligible for narrow mutation path
        XCTAssertEqual(plan.kind, .update)
        XCTAssertEqual(plan.updateIntent, .fontStyle)
        XCTAssertFalse(winCanApplyTextColorHostMutation(plan: plan))
    }

    func testOpaqueCompositeRejectsNarrowPath() {
        let old = Win32DescriptorNode(kind: .composite, typeName: "SomeView", children: [])
        let new = Win32DescriptorNode(kind: .composite, typeName: "SomeView", children: [])
        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(old))
        let plan = winPlanDescriptorTree(old: retained, new: winIdentifyDescriptorTree(new))
        // Opaque composite with no children — can't prove nothing changed
        XCTAssertFalse(winCanApplyTextColorHostMutation(plan: plan))
    }

    func testStaleSlotRejectsNarrowPath() {
        // Simulate a text update where the HWND slot is invalid (0 = null)
        let oldDesc = Win32DescriptorNode(kind: .text, typeName: "Text",
                                           props: .text(Win32TextDescriptor(content: "Old")))
        let newDesc = Win32DescriptorNode(kind: .text, typeName: "Text",
                                           props: .text(Win32TextDescriptor(content: "New")))
        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDesc))
        let plan = winPlanDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDesc))
        XCTAssertTrue(winCanApplyTextColorHostMutation(plan: plan))

        // Execute with no real HWND (nativeSlotID = nil)
        let identified = winIdentifyDescriptorTree(oldDesc)
        let executor = winMakeExecutorTree(from: identified)
        let action = winExecuteDescriptorPlan(old: executor, plan: plan)
        // Slot validation should reject because nativeSlotID is nil
        XCTAssertFalse(winAllSlotsValid(action: action))
    }

    func testDescribeCompositeLeafSubtree() {
        let binding = Binding<Double>(
            get: { 128.0 },
            set: { _ in }
        )

        let node = winDescribeView(VStack {
            Text("Hex")
            Color(red: 1, green: 0, blue: 0)
            Slider(value: binding, in: 0...255, step: 1)
        })

        XCTAssertEqual(node.kind, .vStack)
        XCTAssertEqual(
            node.props,
            .vStack(Win32VStackDescriptor(spacing: 8, alignment: .center))
        )
        XCTAssertEqual(node.children.map(\.kind), [.text, .color, .slider])
    }

    func testDescribeVStackCarriesSpacingAndAlignment() {
        let node = winDescribeView(VStack(alignment: .leading, spacing: 12) {
            Text("A")
            Text("B")
        })

        XCTAssertEqual(node.kind, .vStack)
        XCTAssertEqual(
            node.props,
            .vStack(Win32VStackDescriptor(spacing: 12, alignment: .leading))
        )
        XCTAssertEqual(node.children.map(\.kind), [.text, .text])
    }

    func testDescribeHStackCarriesSpacingAndAlignment() {
        let node = winDescribeView(HStack(alignment: .bottom, spacing: 7) {
            Text("A")
            Text("B")
        })

        XCTAssertEqual(node.kind, .hStack)
        XCTAssertEqual(
            node.props,
            .hStack(Win32HStackDescriptor(spacing: 7, alignment: .bottom))
        )
    }

    func testDescribeZStackCarriesAlignment() {
        let node = winDescribeView(ZStack(alignment: .topTrailing) {
            Text("A")
            Color(red: 1, green: 0, blue: 0)
        })

        XCTAssertEqual(node.kind, .zStack)
        XCTAssertEqual(
            node.props,
            .zStack(Win32ZStackDescriptor(alignment: .topTrailing))
        )
    }

    func testWin32SheetProgrammaticDismissCallsOnDismissOnce() {
        let ctx = testContext()
        var isPresented = true
        var dismissCount = 0
        let binding = Binding<Bool>(
            get: { isPresented },
            set: { isPresented = $0 }
        )

        let presentedView = Text("Host").sheet(isPresented: binding, onDismiss: {
            dismissCount += 1
        }) {
            Text("Sheet")
        }

        _ = winRenderView(presentedView, in: ctx)
        let sheet = win32ActiveSheetWindow(for: testWindow)
        XCTAssertNotNil(sheet)
        XCTAssertTrue(isPresented)

        isPresented = false
        let dismissedView = Text("Host").sheet(isPresented: binding, onDismiss: {
            dismissCount += 1
        }) {
            Text("Sheet")
        }
        _ = winRenderView(dismissedView, in: ctx)

        XCTAssertNil(win32ActiveSheetWindow(for: testWindow))
        XCTAssertFalse(isPresented)
        XCTAssertEqual(dismissCount, 1)
    }

    func testWin32ItemSheetCloseClearsItemAndCallsOnDismissOnce() {
        let ctx = testContext()
        var selectedItem: TestSheetItem? = TestSheetItem(id: 1, title: "Record")
        var dismissCount = 0
        let binding = Binding<TestSheetItem?>(
            get: { selectedItem },
            set: { selectedItem = $0 }
        )

        let view = Text("Host").sheet(item: binding, onDismiss: {
            dismissCount += 1
        }) { item in
            Text(item.title)
        }

        _ = winRenderView(view, in: ctx)
        guard let sheet = win32ActiveSheetWindow(for: testWindow) else {
            return XCTFail("Expected active sheet window")
        }

        _ = SendMessageW(sheet, UINT(WM_CLOSE), 0, 0)

        XCTAssertNil(win32ActiveSheetWindow(for: testWindow))
        XCTAssertNil(selectedItem)
        XCTAssertEqual(dismissCount, 1)
    }

    func testWin32SheetDoesNotDuplicatePopupOnRebuild() {
        let ctx = testContext()
        var isPresented = true
        let binding = Binding<Bool>(
            get: { isPresented },
            set: { isPresented = $0 }
        )
        let view = Text("Host").sheet(isPresented: binding, onDismiss: nil) {
            Text("Sheet")
        }

        _ = winRenderView(view, in: ctx)
        let firstSheet = win32ActiveSheetWindow(for: testWindow)
        XCTAssertNotNil(firstSheet)

        _ = winRenderView(view, in: ctx)
        let secondSheet = win32ActiveSheetWindow(for: testWindow)
        XCTAssertEqual(firstSheet, secondSheet)
        XCTAssertTrue(isPresented)
    }

    func testWin32ItemSheetReplacesPopupWhenIdentityChanges() {
        let ctx = testContext()
        var selectedItem: TestSheetItem? = TestSheetItem(id: 1, title: "First")
        let binding = Binding<TestSheetItem?>(
            get: { selectedItem },
            set: { selectedItem = $0 }
        )

        let firstView = Text("Host").sheet(item: binding, onDismiss: nil) { item in
            Text(item.title)
        }
        _ = winRenderView(firstView, in: ctx)

        let firstSheet = win32ActiveSheetWindow(for: testWindow)
        XCTAssertNotNil(firstSheet)
        XCTAssertEqual(windowText(of: GetWindow(firstSheet, UINT(GW_CHILD))), "First")

        selectedItem = TestSheetItem(id: 2, title: "Second")
        let secondView = Text("Host").sheet(item: binding, onDismiss: nil) { item in
            Text(item.title)
        }
        _ = winRenderView(secondView, in: ctx)

        let secondSheet = win32ActiveSheetWindow(for: testWindow)
        XCTAssertNotNil(secondSheet)
        XCTAssertNotEqual(firstSheet, secondSheet)
        XCTAssertEqual(windowText(of: GetWindow(secondSheet, UINT(GW_CHILD))), "Second")
        XCTAssertEqual(selectedItem?.id, 2)
    }

    func testWin32SheetUsesLatestOnDismissClosureAfterRebuild() {
        let ctx = testContext()
        var isPresented = true
        var firstDismissCount = 0
        var secondDismissCount = 0
        let binding = Binding<Bool>(
            get: { isPresented },
            set: { isPresented = $0 }
        )

        let firstView = Text("Host").sheet(isPresented: binding, onDismiss: {
            firstDismissCount += 1
        }) {
            Text("Sheet")
        }
        _ = winRenderView(firstView, in: ctx)

        let rebuiltView = Text("Host").sheet(isPresented: binding, onDismiss: {
            secondDismissCount += 1
        }) {
            Text("Sheet")
        }
        _ = winRenderView(rebuiltView, in: ctx)

        guard let sheet = win32ActiveSheetWindow(for: testWindow) else {
            return XCTFail("Expected active sheet window")
        }
        _ = SendMessageW(sheet, UINT(WM_CLOSE), 0, 0)

        XCTAssertEqual(firstDismissCount, 0)
        XCTAssertEqual(secondDismissCount, 1)
        XCTAssertFalse(isPresented)
    }

    func testWin32SheetProgrammaticDismissUsesLatestOnDismissClosure() {
        let ctx = testContext()
        var isPresented = true
        var firstDismissCount = 0
        var secondDismissCount = 0
        let binding = Binding<Bool>(
            get: { isPresented },
            set: { isPresented = $0 }
        )

        let firstView = Text("Host").sheet(isPresented: binding, onDismiss: {
            firstDismissCount += 1
        }) {
            Text("Sheet")
        }
        _ = winRenderView(firstView, in: ctx)

        isPresented = false
        let dismissedView = Text("Host").sheet(isPresented: binding, onDismiss: {
            secondDismissCount += 1
        }) {
            Text("Sheet")
        }
        _ = winRenderView(dismissedView, in: ctx)

        XCTAssertEqual(firstDismissCount, 0)
        XCTAssertEqual(secondDismissCount, 1)
        XCTAssertNil(win32ActiveSheetWindow(for: testWindow))
    }

    func testWin32ItemSheetProgrammaticDismissUsesLatestOnDismissClosure() {
        let ctx = testContext()
        var selectedItem: TestSheetItem? = TestSheetItem(id: 1, title: "Record")
        var firstDismissCount = 0
        var secondDismissCount = 0
        let binding = Binding<TestSheetItem?>(
            get: { selectedItem },
            set: { selectedItem = $0 }
        )

        let firstView = Text("Host").sheet(item: binding, onDismiss: {
            firstDismissCount += 1
        }) { item in
            Text(item.title)
        }
        _ = winRenderView(firstView, in: ctx)

        selectedItem = nil
        let dismissedView = Text("Host").sheet(item: binding, onDismiss: {
            secondDismissCount += 1
        }) { item in
            Text(item.title)
        }
        _ = winRenderView(dismissedView, in: ctx)

        XCTAssertEqual(firstDismissCount, 0)
        XCTAssertEqual(secondDismissCount, 1)
        XCTAssertNil(selectedItem)
        XCTAssertNil(win32ActiveSheetWindow(for: testWindow))
    }

    func testDescribePaddingWrapsChild() {
        let node = winDescribeView(Text("pad").padding(top: 1, bottom: 2, leading: 3, trailing: 4))
        XCTAssertEqual(node.kind, .padding)
        XCTAssertEqual(
            node.props,
            .padding(Win32PaddingDescriptor(top: 1, bottom: 2, leading: 3, trailing: 4))
        )
        XCTAssertEqual(node.children.count, 1)
        XCTAssertEqual(node.children[0].kind, .text)
    }

    func testDescribeFrameWrapsChild() {
        let node = winDescribeView(Color(red: 1, green: 0, blue: 0).frame(width: 120, height: 80))
        XCTAssertEqual(node.kind, .frame)
        XCTAssertEqual(
            node.props,
            .frame(
                Win32FrameDescriptor(
                    width: 120,
                    height: 80,
                    minWidth: nil,
                    minHeight: nil,
                    maxWidth: nil,
                    maxHeight: nil,
                    alignment: .center
                )
            )
        )
        XCTAssertEqual(node.children.map(\.kind), [.color])
    }

    func testDescribeBackgroundWrapsChild() {
        let node = winDescribeView(Text("bg").background(.red))
        XCTAssertEqual(node.kind, .background)
        XCTAssertEqual(
            node.props,
            .background(Win32ColorDescriptor(red: 1.0, green: 0.0, blue: 0.0, opacity: 1.0))
        )
        XCTAssertEqual(node.children.map(\.kind), [.text])
    }

    func testDescribeForegroundColorWrapsChild() {
        let node = winDescribeView(Text("fg").foregroundColor(.blue))
        XCTAssertEqual(node.kind, .foregroundColor)
        XCTAssertEqual(
            node.props,
            .foregroundColor(Win32ColorDescriptor(red: 0.0, green: 0.0, blue: 1.0, opacity: 1.0))
        )
        XCTAssertEqual(node.children.map(\.kind), [.text])
    }

    func testDescribeBorderWrapsChild() {
        let node = winDescribeView(
            Color(red: 0.2, green: 0.4, blue: 0.6).border(Color(red: 0.3, green: 0.3, blue: 0.3), width: 2)
        )
        XCTAssertEqual(node.kind, .border)
        XCTAssertEqual(
            node.props,
            .border(
                Win32BorderDescriptor(
                    color: Win32ColorDescriptor(red: 0.3, green: 0.3, blue: 0.3, opacity: 1.0),
                    width: 2
                )
            )
        )
        XCTAssertEqual(node.children.map(\.kind), [.color])
    }

    func testDescribeColorMixerStyleSwatchChain() {
        let node = winDescribeView(
            Color(red: 0.2, green: 0.4, blue: 0.6)
                .frame(width: 120, height: 80)
                .border(Color(red: 0.3, green: 0.3, blue: 0.3))
        )

        XCTAssertEqual(node.kind, .border)
        XCTAssertEqual(node.children.count, 1)
        XCTAssertEqual(node.children[0].kind, .frame)
        XCTAssertEqual(node.children[0].children.map(\.kind), [.color])
    }

    func testIdentifyDescriptorTreeAssignsStructuralPaths() {
        let descriptor = winDescribeView(VStack {
            Text("A")
            Color(red: 1, green: 0, blue: 0)
        }.padding(6))

        let identified = winIdentifyDescriptorTree(descriptor)
        XCTAssertEqual(identified.identity.path, [])
        XCTAssertEqual(identified.children.map(\.identity.path), [[0]])
        XCTAssertEqual(identified.children[0].descriptor.kind, .vStack)
        XCTAssertEqual(identified.children[0].children.map(\.identity.path), [[0, 0], [0, 1]])
    }

    func testMatchDescriptorTreeReusesSameStructure() {
        let oldDescriptor = winDescribeView(
            Color(red: 0.2, green: 0.4, blue: 0.6)
                .frame(width: 120, height: 80)
                .border(Color(red: 0.3, green: 0.3, blue: 0.3))
        )
        let newDescriptor = winDescribeView(
            Color(red: 0.4, green: 0.5, blue: 0.7)
                .frame(width: 120, height: 80)
                .border(Color(red: 0.3, green: 0.3, blue: 0.3))
        )

        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDescriptor))
        let match = winMatchDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDescriptor))

        XCTAssertEqual(match.kind, .reuse)
        XCTAssertEqual(match.children.count, 1)
        XCTAssertEqual(match.children[0].kind, .reuse)
        XCTAssertEqual(match.children[0].children[0].kind, .reuse)
    }

    func testMatchDescriptorTreeReusesVStackWhenOnlyPropsChange() {
        let oldDescriptor = winDescribeView(VStack(alignment: .leading, spacing: 4) {
            Text("A")
            Text("B")
        })
        let newDescriptor = winDescribeView(VStack(alignment: .trailing, spacing: 12) {
            Text("A")
            Text("B")
        })

        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDescriptor))
        let match = winMatchDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDescriptor))

        XCTAssertEqual(match.kind, .reuse)
        XCTAssertEqual(match.oldDescriptor?.props, .vStack(Win32VStackDescriptor(spacing: 4, alignment: .leading)))
        XCTAssertEqual(match.newDescriptor.props, .vStack(Win32VStackDescriptor(spacing: 12, alignment: .trailing)))
    }

    func testMatchDescriptorTreeReplacesOnStackKindChangeAtSamePath() {
        let oldDescriptor = winDescribeView(VStack {
            Text("A")
            Text("B")
        })
        let newDescriptor = winDescribeView(HStack {
            Text("A")
            Text("B")
        })

        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDescriptor))
        let match = winMatchDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDescriptor))

        XCTAssertEqual(match.kind, .replace)
    }

    func testMatchDescriptorTreeReplacesOnChildCountChange() {
        let oldDescriptor = winDescribeView(VStack {
            Text("A")
            Text("B")
        })
        let newDescriptor = winDescribeView(VStack {
            Text("A")
        })

        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDescriptor))
        let match = winMatchDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDescriptor))

        XCTAssertEqual(match.kind, .replace)
    }

    func testMatchDescriptorTreeReplacesOnKindChangeAtPosition() {
        let oldDescriptor = winDescribeView(VStack {
            Text("A")
            Color(red: 1, green: 0, blue: 0)
        })
        let newDescriptor = winDescribeView(VStack {
            Text("A")
            Slider(value: Binding<Double>(get: { 0.5 }, set: { _ in }))
        })

        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDescriptor))
        let match = winMatchDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDescriptor))

        XCTAssertEqual(match.kind, .reuse)
        XCTAssertEqual(match.children.count, 2)
        XCTAssertEqual(match.children[0].kind, .reuse)
        XCTAssertEqual(match.children[1].kind, .replace)
    }

    func testPlanDescriptorTreeCreatesWhenNoRetainedTreeExists() {
        let descriptor = winDescribeView(Text("Hello"))
        let plan = winPlanDescriptorTree(old: nil, new: winIdentifyDescriptorTree(descriptor))

        XCTAssertEqual(plan.kind, .create)
        XCTAssertEqual(plan.updateIntent, .none)
        XCTAssertNil(plan.oldDescriptor)
        XCTAssertEqual(plan.newDescriptor.kind, .text)
    }

    func testPlanDescriptorTreeReusesWhenPropsAreEqual() {
        let oldDescriptor = winDescribeView(Text("Same"))
        let newDescriptor = winDescribeView(Text("Same"))

        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDescriptor))
        let plan = winPlanDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDescriptor))

        XCTAssertEqual(plan.kind, .reuse)
        XCTAssertEqual(plan.updateIntent, .none)
        XCTAssertEqual(plan.oldDescriptor?.props, plan.newDescriptor.props)
    }

    func testPlanDescriptorTreeUpdatesWhenLeafPropsChange() {
        let oldDescriptor = winDescribeView(Text("Old"))
        let newDescriptor = winDescribeView(Text("New"))

        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDescriptor))
        let plan = winPlanDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDescriptor))

        XCTAssertEqual(plan.kind, .update)
        XCTAssertEqual(plan.updateIntent, .textContent)
        XCTAssertEqual(plan.oldDescriptor?.props, .text(Win32TextDescriptor(content: "Old")))
        XCTAssertEqual(plan.newDescriptor.props, .text(Win32TextDescriptor(content: "New")))
    }

    func testPlanDescriptorTreeUsesColorFillIntentForColorPropChange() {
        let oldDescriptor = winDescribeView(Color(red: 0.2, green: 0.4, blue: 0.6))
        let newDescriptor = winDescribeView(Color(red: 0.8, green: 0.1, blue: 0.3))

        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDescriptor))
        let plan = winPlanDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDescriptor))

        XCTAssertEqual(plan.kind, .update)
        XCTAssertEqual(plan.updateIntent, .colorFill)
    }

    func testPlanDescriptorTreeUsesSliderValueIntentForValueOnlyChange() {
        let oldDescriptor = winDescribeView(Slider(
            value: Binding<Double>(get: { 10 }, set: { _ in }),
            in: 0...255,
            step: 1
        ))
        let newDescriptor = winDescribeView(Slider(
            value: Binding<Double>(get: { 42 }, set: { _ in }),
            in: 0...255,
            step: 1
        ))

        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDescriptor))
        let plan = winPlanDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDescriptor))

        XCTAssertEqual(plan.kind, .update)
        XCTAssertEqual(plan.updateIntent, .sliderValue)
    }

    func testPlanDescriptorTreeUsesSliderConfigurationIntentForRangeChange() {
        let oldDescriptor = winDescribeView(Slider(
            value: Binding<Double>(get: { 10 }, set: { _ in }),
            in: 0...100,
            step: 1
        ))
        let newDescriptor = winDescribeView(Slider(
            value: Binding<Double>(get: { 10 }, set: { _ in }),
            in: 0...255,
            step: 1
        ))

        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDescriptor))
        let plan = winPlanDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDescriptor))

        XCTAssertEqual(plan.kind, .update)
        XCTAssertEqual(plan.updateIntent, .sliderConfiguration)
    }

    func testPlanDescriptorTreeUsesSliderConfigurationIntentForStepChange() {
        let oldDescriptor = winDescribeView(Slider(
            value: Binding<Double>(get: { 10 }, set: { _ in }),
            in: 0...255,
            step: 1
        ))
        let newDescriptor = winDescribeView(Slider(
            value: Binding<Double>(get: { 10 }, set: { _ in }),
            in: 0...255,
            step: 5
        ))

        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDescriptor))
        let plan = winPlanDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDescriptor))

        XCTAssertEqual(plan.kind, .update)
        XCTAssertEqual(plan.updateIntent, .sliderConfiguration)
    }

    func testPlanDescriptorTreeUpdatesWhenStackPropsChange() {
        let oldDescriptor = winDescribeView(VStack(alignment: .leading, spacing: 4) {
            Text("A")
            Text("B")
        })
        let newDescriptor = winDescribeView(VStack(alignment: .trailing, spacing: 12) {
            Text("A")
            Text("B")
        })

        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDescriptor))
        let plan = winPlanDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDescriptor))

        XCTAssertEqual(plan.kind, .update)
        XCTAssertEqual(plan.updateIntent, .vStackLayout)
        XCTAssertEqual(plan.children.map(\.kind), [.reuse, .reuse])
    }

    func testPlanDescriptorTreeUsesFrameLayoutIntentForFramePropChange() {
        let oldDescriptor = winDescribeView(Text("A").frame(width: 100, height: 40))
        let newDescriptor = winDescribeView(Text("A").frame(width: 140, height: 60))

        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDescriptor))
        let plan = winPlanDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDescriptor))

        XCTAssertEqual(plan.kind, .update)
        XCTAssertEqual(plan.updateIntent, .frameLayout)
        XCTAssertEqual(plan.children.map(\.kind), [.reuse])
    }

    func testPlanDescriptorTreeKeepsParentReuseWhenOnlyChildPropsChange() {
        let oldDescriptor = winDescribeView(VStack {
            Text("A")
            Text("B")
        })
        let newDescriptor = winDescribeView(VStack {
            Text("A")
            Text("C")
        })

        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDescriptor))
        let plan = winPlanDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDescriptor))

        XCTAssertEqual(plan.kind, .reuse)
        XCTAssertEqual(plan.updateIntent, .none)
        XCTAssertEqual(plan.children.count, 2)
        XCTAssertEqual(plan.children[0].kind, .reuse)
        XCTAssertEqual(plan.children[1].kind, .update)
        XCTAssertEqual(plan.children[1].updateIntent, .textContent)
    }

    func testPlanDescriptorTreeReplacesWhenKindChangesAtSamePath() {
        let oldDescriptor = winDescribeView(VStack {
            Text("A")
            Text("B")
        })
        let newDescriptor = winDescribeView(HStack {
            Text("A")
            Text("B")
        })

        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDescriptor))
        let plan = winPlanDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDescriptor))

        XCTAssertEqual(plan.kind, .replace)
        XCTAssertEqual(plan.updateIntent, .none)
        XCTAssertEqual(plan.oldDescriptor?.kind, .vStack)
        XCTAssertEqual(plan.newDescriptor.kind, .hStack)
    }

    func testPlanDescriptorTreeReusesGenericWrapperWhenOnlyChildKindChanges() {
        let oldDescriptor = winDescribeView(Text("A").padding(8))
        let newDescriptor = winDescribeView(Color(red: 1, green: 0, blue: 0).padding(8))

        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDescriptor))
        let plan = winPlanDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDescriptor))

        XCTAssertEqual(plan.kind, .reuse)
        XCTAssertEqual(plan.updateIntent, .none)
        XCTAssertEqual(plan.newDescriptor.kind, .padding)
        XCTAssertEqual(plan.children.count, 1)
        XCTAssertEqual(plan.children[0].kind, .replace)
        XCTAssertEqual(plan.children[0].updateIntent, .none)
        XCTAssertEqual(plan.children[0].oldDescriptor?.kind, .text)
        XCTAssertEqual(plan.children[0].newDescriptor.kind, .color)
    }

    func testPlanDescriptorTreeUsesHStackLayoutIntentForHStackPropChange() {
        let oldDescriptor = winDescribeView(HStack(alignment: .top, spacing: 2) {
            Text("A")
            Text("B")
        })
        let newDescriptor = winDescribeView(HStack(alignment: .bottom, spacing: 8) {
            Text("A")
            Text("B")
        })

        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDescriptor))
        let plan = winPlanDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDescriptor))

        XCTAssertEqual(plan.kind, .update)
        XCTAssertEqual(plan.updateIntent, .hStackLayout)
    }

    func testPlanDescriptorTreeUsesZStackLayoutIntentForAlignmentChange() {
        let oldDescriptor = winDescribeView(ZStack(alignment: .center) {
            Text("A")
            Color(red: 1, green: 0, blue: 0)
        })
        let newDescriptor = winDescribeView(ZStack(alignment: .topLeading) {
            Text("A")
            Color(red: 1, green: 0, blue: 0)
        })

        let retained = winRetainDescriptorTree(winIdentifyDescriptorTree(oldDescriptor))
        let plan = winPlanDescriptorTree(old: retained, new: winIdentifyDescriptorTree(newDescriptor))

        XCTAssertEqual(plan.kind, .update)
        XCTAssertEqual(plan.updateIntent, .zStackLayout)
    }

    func testExecuteDescriptorPlanCreatesExecutorNodeTree() {
        let identified = winIdentifyDescriptorTree(winDescribeView(VStack {
            Text("A")
            Text("B")
        }))
        let plan = winPlanDescriptorTree(old: nil, new: identified)
        let action = winExecuteDescriptorPlan(old: nil, plan: plan)

        XCTAssertEqual(action.kind, .create)
        XCTAssertEqual(action.updateIntent, .none)
        XCTAssertEqual(action.resultingNode.kind, .vStack)
        XCTAssertEqual(action.resultingNode.children.map(\.kind), [.text, .text])
        XCTAssertEqual(action.children.map(\.kind), [.create, .create])
    }

    func testExecuteDescriptorPlanUpdatesLeafAndRewritesRetainedMetadata() {
        let oldIdentified = winIdentifyDescriptorTree(winDescribeView(Text("Old")))
        let oldExecutor = winMakeExecutorTree(from: oldIdentified, nativeSlotID: 42)
        let newPlan = winPlanDescriptorTree(
            old: winRetainDescriptorTree(oldIdentified),
            new: winIdentifyDescriptorTree(winDescribeView(Text("New")))
        )
        let action = winExecuteDescriptorPlan(old: oldExecutor, plan: newPlan)

        XCTAssertEqual(action.kind, .update)
        XCTAssertEqual(action.updateIntent, .textContent)
        XCTAssertEqual(action.previousNode?.nativeSlotID, 42)
        XCTAssertEqual(action.resultingNode.nativeSlotID, 42)
        XCTAssertEqual(action.resultingNode.lastDescriptor.props, .text(Win32TextDescriptor(content: "New")))
    }

    func testExecuteDescriptorPlanKeepsParentAndReplacesChildUnderWrapper() {
        let oldIdentified = winIdentifyDescriptorTree(winDescribeView(Text("A").padding(8)))
        let oldExecutor = winMakeExecutorTree(from: oldIdentified, nativeSlotID: 7)
        let newPlan = winPlanDescriptorTree(
            old: winRetainDescriptorTree(oldIdentified),
            new: winIdentifyDescriptorTree(winDescribeView(Color(red: 1, green: 0, blue: 0).padding(8)))
        )
        let action = winExecuteDescriptorPlan(old: oldExecutor, plan: newPlan)

        XCTAssertEqual(action.kind, .keep)
        XCTAssertEqual(action.updateIntent, .none)
        XCTAssertEqual(action.resultingNode.nativeSlotID, 7)
        XCTAssertEqual(action.children.count, 1)
        XCTAssertEqual(action.children[0].kind, .replace)
        XCTAssertEqual(action.children[0].previousNode?.kind, .text)
        XCTAssertEqual(action.children[0].resultingNode.kind, .color)
    }

    func testExecuteDescriptorPlanUsesFrameLayoutUpdateIntent() {
        let oldIdentified = winIdentifyDescriptorTree(winDescribeView(Text("A").frame(width: 100, height: 40)))
        let oldExecutor = winMakeExecutorTree(from: oldIdentified, nativeSlotID: 3)
        let newPlan = winPlanDescriptorTree(
            old: winRetainDescriptorTree(oldIdentified),
            new: winIdentifyDescriptorTree(winDescribeView(Text("A").frame(width: 140, height: 60)))
        )
        let action = winExecuteDescriptorPlan(old: oldExecutor, plan: newPlan)

        XCTAssertEqual(action.kind, .update)
        XCTAssertEqual(action.updateIntent, .frameLayout)
        XCTAssertEqual(action.children.map(\.kind), [.keep])
        XCTAssertEqual(action.resultingNode.lastDescriptor.props, .frame(
            Win32FrameDescriptor(
                width: 140,
                height: 60,
                minWidth: nil,
                minHeight: nil,
                maxWidth: nil,
                maxHeight: nil,
                alignment: .center
            )
        ))
    }

    func testExecuteDescriptorPlanPreservesSliderIntentDistinction() {
        let oldIdentified = winIdentifyDescriptorTree(winDescribeView(Slider(
            value: Binding<Double>(get: { 10 }, set: { _ in }),
            in: 0...255,
            step: 1
        )))
        let oldExecutor = winMakeExecutorTree(from: oldIdentified, nativeSlotID: 9)

        let valuePlan = winPlanDescriptorTree(
            old: winRetainDescriptorTree(oldIdentified),
            new: winIdentifyDescriptorTree(winDescribeView(Slider(
                value: Binding<Double>(get: { 20 }, set: { _ in }),
                in: 0...255,
                step: 1
            )))
        )
        let configPlan = winPlanDescriptorTree(
            old: winRetainDescriptorTree(oldIdentified),
            new: winIdentifyDescriptorTree(winDescribeView(Slider(
                value: Binding<Double>(get: { 10 }, set: { _ in }),
                in: 0...100,
                step: 5
            )))
        )

        let valueAction = winExecuteDescriptorPlan(old: oldExecutor, plan: valuePlan)
        let configAction = winExecuteDescriptorPlan(old: oldExecutor, plan: configPlan)

        XCTAssertEqual(valueAction.kind, .update)
        XCTAssertEqual(valueAction.updateIntent, .sliderValue)
        XCTAssertEqual(configAction.kind, .update)
        XCTAssertEqual(configAction.updateIntent, .sliderConfiguration)
    }

    func testExecuteDescriptorPlanCarriesFullSubtreeForNonLeafReplace() {
        let oldIdentified = winIdentifyDescriptorTree(winDescribeView(VStack {
            Text("A")
            Text("B")
        }))
        let oldExecutor = winMakeExecutorTree(from: oldIdentified, nativeSlotID: 11)
        let newPlan = winPlanDescriptorTree(
            old: winRetainDescriptorTree(oldIdentified),
            new: winIdentifyDescriptorTree(winDescribeView(HStack {
                Text("A")
                Text("B")
            }))
        )

        let action = winExecuteDescriptorPlan(old: oldExecutor, plan: newPlan)

        XCTAssertEqual(action.kind, .replace)
        XCTAssertEqual(action.previousNode?.kind, .vStack)
        XCTAssertEqual(action.resultingNode.kind, .hStack)
        XCTAssertEqual(action.children.map(\.kind), [.create, .create])
        XCTAssertEqual(action.resultingNode.children.map(\.kind), [.text, .text])
    }

    func testApplyHookReturnsCreatedForCreateAction() {
        let identified = winIdentifyDescriptorTree(winDescribeView(VStack {
            Text("A")
            Text("B")
        }))
        let action = winExecuteDescriptorPlan(
            old: nil,
            plan: winPlanDescriptorTree(old: nil, new: identified)
        )

        let result = winApplyHook(action: action)

        XCTAssertEqual(result.kind, .created)
        XCTAssertEqual(result.updateIntent, .none)
        XCTAssertEqual(result.children.map(\.kind), [.created, .created])
    }

    func testApplyHookReturnsNoOpForKeepAction() {
        let oldIdentified = winIdentifyDescriptorTree(winDescribeView(VStack {
            Text("A")
            Text("B")
        }))
        let action = winExecuteDescriptorPlan(
            old: winMakeExecutorTree(from: oldIdentified, nativeSlotID: 1),
            plan: winPlanDescriptorTree(
                old: winRetainDescriptorTree(oldIdentified),
                new: winIdentifyDescriptorTree(winDescribeView(VStack {
                    Text("A")
                    Text("B")
                }))
            )
        )

        let result = winApplyHook(action: action)

        XCTAssertEqual(result.kind, .noOp)
        XCTAssertEqual(result.updateIntent, .none)
        XCTAssertEqual(result.children.map(\.kind), [.noOp, .noOp])
    }

    func testApplyHookDispatchesTextContentIntent() {
        let oldIdentified = winIdentifyDescriptorTree(winDescribeView(Text("Old")))
        let action = winExecuteDescriptorPlan(
            old: winMakeExecutorTree(from: oldIdentified, nativeSlotID: 2),
            plan: winPlanDescriptorTree(
                old: winRetainDescriptorTree(oldIdentified),
                new: winIdentifyDescriptorTree(winDescribeView(Text("New")))
            )
        )

        let result = winApplyHook(action: action)

        XCTAssertEqual(result.kind, .updated)
        XCTAssertEqual(result.updateIntent, .textContent)
    }

    func testApplyHookDispatchesColorFillIntent() {
        let oldIdentified = winIdentifyDescriptorTree(winDescribeView(Color(red: 0.1, green: 0.2, blue: 0.3)))
        let action = winExecuteDescriptorPlan(
            old: winMakeExecutorTree(from: oldIdentified, nativeSlotID: 3),
            plan: winPlanDescriptorTree(
                old: winRetainDescriptorTree(oldIdentified),
                new: winIdentifyDescriptorTree(winDescribeView(Color(red: 0.7, green: 0.8, blue: 0.9)))
            )
        )

        let result = winApplyHook(action: action)

        XCTAssertEqual(result.kind, .updated)
        XCTAssertEqual(result.updateIntent, .colorFill)
    }

    func testApplyHookDispatchesSliderValueAndConfigurationSeparately() {
        let oldIdentified = winIdentifyDescriptorTree(winDescribeView(Slider(
            value: Binding<Double>(get: { 10 }, set: { _ in }),
            in: 0...255,
            step: 1
        )))
        let oldExecutor = winMakeExecutorTree(from: oldIdentified, nativeSlotID: 4)

        let valueResult = winApplyHook(action: winExecuteDescriptorPlan(
            old: oldExecutor,
            plan: winPlanDescriptorTree(
                old: winRetainDescriptorTree(oldIdentified),
                new: winIdentifyDescriptorTree(winDescribeView(Slider(
                    value: Binding<Double>(get: { 20 }, set: { _ in }),
                    in: 0...255,
                    step: 1
                )))
            )
        ))

        let configResult = winApplyHook(action: winExecuteDescriptorPlan(
            old: oldExecutor,
            plan: winPlanDescriptorTree(
                old: winRetainDescriptorTree(oldIdentified),
                new: winIdentifyDescriptorTree(winDescribeView(Slider(
                    value: Binding<Double>(get: { 10 }, set: { _ in }),
                    in: 0...100,
                    step: 5
                )))
            )
        ))

        XCTAssertEqual(valueResult.kind, .updated)
        XCTAssertEqual(valueResult.updateIntent, .sliderValue)
        XCTAssertEqual(configResult.kind, .updated)
        XCTAssertEqual(configResult.updateIntent, .sliderConfiguration)
    }

    func testApplyHookReturnsReplacedWithCreatedChildrenForNonLeafReplace() {
        let oldIdentified = winIdentifyDescriptorTree(winDescribeView(VStack {
            Text("A")
            Text("B")
        }))
        let action = winExecuteDescriptorPlan(
            old: winMakeExecutorTree(from: oldIdentified, nativeSlotID: 5),
            plan: winPlanDescriptorTree(
                old: winRetainDescriptorTree(oldIdentified),
                new: winIdentifyDescriptorTree(winDescribeView(HStack {
                    Text("A")
                    Text("B")
                }))
            )
        )

        let result = winApplyHook(action: action)

        XCTAssertEqual(result.kind, .replaced)
        XCTAssertEqual(result.updateIntent, .none)
        XCTAssertEqual(result.children.map(\.kind), [.created, .created])
    }

    func testWinSetTextContentUpdatesRealStaticControl() {
        let ctx = testContext()
        let hwnd = winRenderView(Text("Old"), in: ctx)!

        XCTAssertTrue(winSetTextContent(hwnd: hwnd, text: "New"))

        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: 64)
        defer { buf.deallocate() }
        GetWindowTextW(hwnd, buf, 64)
        XCTAssertEqual(String(decodingCString: buf, as: UTF16.self), "New")
    }

    func testApplyHookMutationUpdatesRealStaticControlForTextContent() {
        let ctx = testContext()
        let hwnd = winRenderView(Text("Old"), in: ctx)!
        let oldIdentified = winIdentifyDescriptorTree(winDescribeView(Text("Old")))
        let oldExecutor = winMakeExecutorTree(from: oldIdentified, nativeSlotID: winNativeSlotID(for: hwnd))
        let action = winExecuteDescriptorPlan(
            old: oldExecutor,
            plan: winPlanDescriptorTree(
                old: winRetainDescriptorTree(oldIdentified),
                new: winIdentifyDescriptorTree(winDescribeView(Text("New")))
            )
        )

        let result = winApplyHookMutation(action: action)

        XCTAssertEqual(result.kind, .updated)
        XCTAssertEqual(result.updateIntent, .textContent)

        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: 64)
        defer { buf.deallocate() }
        GetWindowTextW(hwnd, buf, 64)
        XCTAssertEqual(String(decodingCString: buf, as: UTF16.self), "New")
    }

    func testApplyHookMutationReportsFailureForMissingTextNativeSlot() {
        let oldIdentified = winIdentifyDescriptorTree(winDescribeView(Text("Old")))
        let oldRetained = winRetainDescriptorTree(oldIdentified)
        let oldExecutor = winMakeExecutorTree(from: oldIdentified)
        let action = winExecuteDescriptorPlan(
            old: oldExecutor,
            plan: winPlanDescriptorTree(
                old: oldRetained,
                new: winIdentifyDescriptorTree(winDescribeView(Text("New")))
            )
        )

        let result = winApplyHookMutation(action: action)

        XCTAssertEqual(result.kind, .updated)
        XCTAssertEqual(result.updateIntent, .textContent)
        XCTAssertFalse(result.mutationSucceeded)
        XCTAssertFalse(winHookMutationSucceeded(result))
    }

    func testWinSetColorFillUpdatesRealColorControlState() {
        let ctx = testContext()
        let hwnd = winRenderView(Color(red: 0.1, green: 0.2, blue: 0.3), in: ctx)!
        let nativeSlotID = winNativeSlotID(for: hwnd)

        XCTAssertEqual(
            winCurrentColorFill(nativeSlotID: nativeSlotID),
            Win32ColorDescriptor(red: 0.1, green: 0.2, blue: 0.3, opacity: 1.0)
        )
        XCTAssertTrue(
            winSetColorFill(
                nativeSlotID: nativeSlotID,
                color: Win32ColorDescriptor(red: 0.7, green: 0.8, blue: 0.9, opacity: 0.6)
            )
        )
        XCTAssertEqual(
            winCurrentColorFill(nativeSlotID: nativeSlotID),
            Win32ColorDescriptor(red: 0.7, green: 0.8, blue: 0.9, opacity: 0.6)
        )
    }

    func testWinSetColorFillRejectsNonColorControl() {
        let ctx = testContext()
        let hwnd = winRenderView(Text("Not color"), in: ctx)!

        XCTAssertFalse(
            winSetColorFill(
                nativeSlotID: winNativeSlotID(for: hwnd),
                color: Win32ColorDescriptor(red: 1, green: 0, blue: 0, opacity: 1)
            )
        )
    }

    func testApplyHookMutationUpdatesRealColorControlForColorFill() {
        let ctx = testContext()
        let hwnd = winRenderView(Color(red: 0.1, green: 0.2, blue: 0.3), in: ctx)!
        let oldIdentified = winIdentifyDescriptorTree(winDescribeView(Color(red: 0.1, green: 0.2, blue: 0.3)))
        let oldExecutor = winMakeExecutorTree(from: oldIdentified, nativeSlotID: winNativeSlotID(for: hwnd))
        let action = winExecuteDescriptorPlan(
            old: oldExecutor,
            plan: winPlanDescriptorTree(
                old: winRetainDescriptorTree(oldIdentified),
                new: winIdentifyDescriptorTree(winDescribeView(Color(red: 0.7, green: 0.8, blue: 0.9, opacity: 0.6)))
            )
        )

        let result = winApplyHookMutation(action: action)

        XCTAssertEqual(result.kind, .updated)
        XCTAssertEqual(result.updateIntent, .colorFill)
        XCTAssertEqual(
            winCurrentColorFill(nativeSlotID: winNativeSlotID(for: hwnd)),
            Win32ColorDescriptor(red: 0.7, green: 0.8, blue: 0.9, opacity: 0.6)
        )
    }

    func testButtonCreatesHWND() {
        let ctx = testContext()
        let hwnd = winRenderView(Button("Click Me", action: {}), in: ctx)
        XCTAssertNotNil(hwnd)

        // D2D flat button uses a custom surface class (no window text)
        XCTAssertEqual(className(of: hwnd!), "SwiftUID2DSurface")
    }

    func testSpacerIsMarkedAsSpacer() {
        let ctx = testContext()
        let hwnd = winRenderView(Spacer(), in: ctx)
        XCTAssertNotNil(hwnd)
        XCTAssertTrue(isSpacerHwnd(hwnd!), "Spacer HWND should be detected by isSpacerHwnd")
    }

    func testVStackCreatesContainerWithChildren() {
        let ctx = testContext()
        let hwnd = winRenderView(VStack {
            Text("A")
            Text("B")
        }, in: ctx)
        XCTAssertNotNil(hwnd)

        // Count children
        var count = 0
        var child = GetWindow(hwnd!, UINT(GW_CHILD))
        while child != nil {
            count += 1
            child = GetWindow(child!, UINT(GW_HWNDNEXT))
        }
        XCTAssertEqual(count, 2, "VStack with 2 Text children should have 2 child HWNDs")
    }

    func testHStackCreatesContainerWithChildren() {
        let ctx = testContext()
        let hwnd = winRenderView(HStack(spacing: 4) {
            Text("X")
            Text("Y")
            Text("Z")
        }, in: ctx)
        XCTAssertNotNil(hwnd)

        var count = 0
        var child = GetWindow(hwnd!, UINT(GW_CHILD))
        while child != nil {
            count += 1
            child = GetWindow(child!, UINT(GW_HWNDNEXT))
        }
        XCTAssertEqual(count, 3)
    }

    func testForEachRendersMultipleChildren() {
        let ctx = testContext()
        let forEach = ForEach(0..<4) { i in Text("Item \(i)") }
        let hwnd = winRenderView(forEach, in: ctx)
        XCTAssertNotNil(hwnd)

        var count = 0
        var child = GetWindow(hwnd!, UINT(GW_CHILD))
        while child != nil {
            count += 1
            child = GetWindow(child!, UINT(GW_HWNDNEXT))
        }
        XCTAssertEqual(count, 4, "ForEach(0..<4) should produce 4 child HWNDs")
    }

    // MARK: - Modifier HWND tests

    func testPaddingWrapsInContainer() {
        let ctx = testContext()
        let hwnd = winRenderView(Text("pad me").padding(10), in: ctx)
        XCTAssertNotNil(hwnd)

        // The padding wrapper should contain a child
        let child = GetWindow(hwnd!, UINT(GW_CHILD))
        XCTAssertNotNil(child, "PaddedView should have a child HWND inside the container")
    }

    func testFrameSetsSize() {
        let ctx = testContext()
        let hwnd = winRenderView(Text("framed").frame(width: 150, height: 80), in: ctx)
        XCTAssertNotNil(hwnd)

        var rect = RECT()
        GetWindowRect(hwnd!, &rect)
        let w = rect.right - rect.left
        let h = rect.bottom - rect.top
        XCTAssertEqual(w, 150, "Frame width should be 150")
        XCTAssertEqual(h, 80, "Frame height should be 80")
    }

    func testOffsetPositionsChildWithinWrapper() {
        let ctx = testContext()
        let plain = winRenderView(Text("offset"), in: ctx)!
        var plainRect = RECT()
        GetWindowRect(plain, &plainRect)
        let plainW = plainRect.right - plainRect.left
        let plainH = plainRect.bottom - plainRect.top

        let hwnd = winRenderView(Text("offset").offset(x: 12, y: 8), in: ctx)
        XCTAssertNotNil(hwnd)

        guard let wrapper = hwnd else { return }
        guard let child = GetWindow(wrapper, UINT(GW_CHILD)) else {
            XCTFail("OffsetView should wrap its content in a container")
            return
        }

        var wrapperRect = RECT()
        var childRect = RECT()
        GetWindowRect(wrapper, &wrapperRect)
        GetWindowRect(child, &childRect)

        XCTAssertEqual(wrapperRect.right - wrapperRect.left, plainW,
                       "Offset wrapper should preserve the original layout width")
        XCTAssertEqual(wrapperRect.bottom - wrapperRect.top, plainH,
                       "Offset wrapper should preserve the original layout height")
        XCTAssertEqual(childRect.left - wrapperRect.left, 12, "Offset child x should be preserved")
        XCTAssertEqual(childRect.top - wrapperRect.top, 8, "Offset child y should be preserved")
    }

    func testForegroundColorWrapsChild() {
        let ctx = testContext()
        let hwnd = winRenderView(Text("blue").foregroundColor(.blue), in: ctx)
        XCTAssertNotNil(hwnd)

        // foregroundColor wraps the child in a container
        let child = GetWindow(hwnd!, UINT(GW_CHILD))
        XCTAssertNotNil(child, "ForegroundColorView should wrap child in container")
    }

    /// Text color a Static leaf would get: send WM_CTLCOLORSTATIC to its parent
    /// with a scratch DC, as the control itself does when painting.
    private func staticTextColor(in root: HWND) -> COLORREF? {
        var leaf: HWND = root
        while let child = GetWindow(leaf, UINT(GW_CHILD)) { leaf = child }
        guard className(of: leaf) == "Static", let parent = GetParent(leaf) else { return nil }
        guard let hdc = CreateCompatibleDC(nil) else { return nil }
        defer { DeleteDC(hdc) }
        _ = SendMessageW(parent, UINT(WM_CTLCOLORSTATIC),
                         WPARAM(UInt(bitPattern: Int(bitPattern: hdc))),
                         LPARAM(Int(bitPattern: leaf)))
        return GetTextColor(hdc)
    }

    func testForegroundColorReachesTextThroughBackground() {
        let ctx = testContext()
        let view = Text("Tap me").padding(8).background(Color.blue).foregroundColor(.white)
        let hwnd = winRenderView(view, in: ctx)!
        XCTAssertEqual(staticTextColor(in: hwnd), win32_RGB(255, 255, 255),
                       "Outer .foregroundColor() should color text inside .background()")
    }

    func testInnermostForegroundColorWins() {
        let ctx = testContext()
        let view = Text("Red").foregroundColor(.red).padding(4).foregroundColor(.blue)
        let hwnd = winRenderView(view, in: ctx)!
        let red = Color.red
        XCTAssertEqual(staticTextColor(in: hwnd),
                       win32_RGB(UInt8(red.red * 255), UInt8(red.green * 255), UInt8(red.blue * 255)),
                       "Inner .foregroundColor() should override an outer one")
    }

    func testDistributeFlexibleSpaceRespectsCaps() {
        // Capped child stops at its max; the rest goes to the uncapped one.
        XCTAssertEqual(distributeFlexibleSpace(300, caps: [100, nil]), [100, 200])
        // A cap above the even share doesn't bind.
        XCTAssertEqual(distributeFlexibleSpace(300, caps: [200, nil]), [150, 150])
        XCTAssertEqual(distributeFlexibleSpace(90, caps: [nil, nil, nil]), [30, 30, 30])
    }

    /// Width of the HStack's first child after laying the stack out at 400px.
    private func firstChildWidthInWideHStack<V: View>(_ view: V) -> Int32 {
        let ctx = testContext()
        let stack = winRenderView(HStack(spacing: 0) { view }, in: ctx)!
        SetWindowPos(stack, nil, 0, 0, 400, 40, UINT(SWP_NOZORDER | SWP_NOMOVE))
        let child = GetWindow(stack, UINT(GW_CHILD))!
        var r = RECT()
        GetWindowRect(child, &r)
        return r.right - r.left
    }

    func testFlexibleFrameGrowsToFiniteMaxWidth() {
        let w = firstChildWidthInWideHStack(Text("Flex").frame(minWidth: 40, maxWidth: 100))
        XCTAssertEqual(w, 100, "frame(minWidth:maxWidth:) should take offered space up to its max")
    }

    func testFlexibleFrameCapSurvivesBackgroundWrapper() {
        let w = firstChildWidthInWideHStack(
            Text("Flex").frame(minWidth: 40, maxWidth: 100).background(Color.green))
        XCTAssertEqual(w, 100, "A background around a bounded frame should stop at the same max")
    }

    func testPixelCapRejectsUnboundedValues() {
        XCTAssertEqual(pixelCap(100), 100)
        XCTAssertEqual(pixelCap(99.2), 100)
        XCTAssertNil(pixelCap(.infinity))
        XCTAssertNil(pixelCap(.greatestFiniteMagnitude))
        XCTAssertNil(pixelCap(Double(Int32.max) + 1))
    }

    func testGreatestFiniteMaxWidthExpandsWithoutCap() {
        // Converting this to Int32 used to trap; it should act like .infinity.
        let hwnd = winRenderView(Text("Fill").frame(maxWidth: .greatestFiniteMagnitude), in: testContext())!
        XCTAssertTrue(shouldExpandWidth(hwnd))
        XCTAssertNil(expandMaxWidth(hwnd))
    }

    func testExplicitExtraKeepsCapWhenContainerAlreadyStretched() {
        // A ViewHost container has been stretched by its parent before a
        // rebuild re-derives its flags; measuring container - child would
        // inflate the cap (800 - 40 + 100).
        let ctx = testContext()
        let child = winRenderView(Text("Flex").frame(minWidth: 40, maxWidth: 100), in: ctx)!
        let container = CreateWindowExW(0, win32_WC_STATIC(), nil, DWORD(WS_CHILD),
                                         0, 0, 800, 40, ctx.parent, nil, ctx.hInstance, nil)!
        defer { DestroyWindow(container) }

        propagateExpandFlags(from: child, to: container, extraWidth: 0, extraHeight: 0)
        XCTAssertEqual(expandMaxWidth(container), 100)

        clearExpandFlags(container)
        XCTAssertFalse(shouldExpandWidth(container))
        XCTAssertNil(expandMaxWidth(container), "clearExpandFlags should drop the cap too")
    }

    func testInheritedBackgroundCacheRefreshesOnlyWhenInvalidated() {
        let ctx = testContext()
        let blueRoot = winRenderView(Text("x").background(Color.blue), in: ctx)!
        let redRoot = winRenderView(Text("y").background(Color.red), in: ctx)!
        // The Static leaf's parent is the background container.
        var leaf = blueRoot
        while let c = GetWindow(leaf, UINT(GW_CHILD)) { leaf = c }

        var cache = InheritedBackgroundCache()
        XCTAssertEqual(cache.color(for: leaf).b, 1, "should resolve the blue background")

        // Move the leaf under the red background without invalidating:
        // the cached blue is reused (that's the point of the cache).
        SetParent(leaf, redRoot)
        XCTAssertEqual(cache.color(for: leaf).b, 1)

        invalidateInheritedBackgrounds()
        let refreshed = cache.color(for: leaf)
        XCTAssertEqual(refreshed.r, 1, "invalidation should pick up the new red background")
        XCTAssertEqual(refreshed.b, 0)
    }

    func testForegroundColorMakesButtonsOwnerDrawn() {
        let ctx = testContext()
        let hwnd = winRenderView(Button("Tinted", action: {}).foregroundColor(.blue), in: ctx)
        XCTAssertNotNil(hwnd)

        // Find the D2D flat button leaf
        var button: HWND = hwnd!
        while let child = GetWindow(button, UINT(GW_CHILD)) {
            button = child
        }
        XCTAssertEqual(className(of: button), "SwiftUID2DSurface",
                       "Button inside foregroundColor should be a D2D surface")

        // Verify foreground color was propagated to the FlatButtonState
        var refData: DWORD_PTR = 0
        if GetWindowSubclass(button, flatButtonProc, 48, &refData), refData != 0 {
            let state = Unmanaged<FlatButtonState>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(refData))!
            ).takeUnretainedValue()
            XCTAssertNotNil(state.textColorR, "FlatButtonState should have custom text color after .foregroundColor()")
        } else {
            XCTFail("D2D button should have FlatButtonState subclass")
        }
    }

    func testBackgroundWrapsChild() {
        let ctx = testContext()
        let hwnd = winRenderView(Text("bg").background(.red), in: ctx)
        XCTAssertNotNil(hwnd)

        let child = GetWindow(hwnd!, UINT(GW_CHILD))
        XCTAssertNotNil(child, "BackgroundView should wrap child in container")
    }

    func testFontChangesTextSize() {
        let ctx = testContext()

        // Render text without font
        let plain = winRenderView(Text("ABC"), in: ctx)!
        var plainRect = RECT()
        GetWindowRect(plain, &plainRect)
        let plainH = plainRect.bottom - plainRect.top

        // Render text with large title font
        let fonted = winRenderView(Text("ABC").font(.largeTitle), in: ctx)!
        // Font is applied recursively — find the actual STATIC control
        var fontedH: Int32 = 0
        func findStaticHeight(_ hwnd: HWND) {
            let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: 64)
            defer { buf.deallocate() }
            let len = GetClassNameW(hwnd, buf, 64)
            if len > 0 {
                let cls = String(decodingCString: buf, as: UTF16.self)
                if cls == "Static" {
                    var r = RECT()
                    GetWindowRect(hwnd, &r)
                    fontedH = r.bottom - r.top
                    return
                }
            }
            var child = GetWindow(hwnd, UINT(GW_CHILD))
            while let c = child {
                findStaticHeight(c)
                if fontedH > 0 { return }
                child = GetWindow(c, UINT(GW_HWNDNEXT))
            }
        }
        findStaticHeight(fonted)

        XCTAssertGreaterThan(fontedH, plainH,
            "Text with .largeTitle should be taller than plain text")
    }

    func testFontChangesButtonSize() {
        let ctx = testContext()

        let plain = winRenderView(Button("Resize Me", action: {}), in: ctx)!
        var plainRect = RECT()
        GetWindowRect(plain, &plainRect)
        let plainH = plainRect.bottom - plainRect.top

        let fonted = winRenderView(Button("Resize Me", action: {}).font(.largeTitle), in: ctx)!

        // Find the innermost leaf HWND (font modifier wraps the button)
        var button: HWND = fonted
        while let child = GetWindow(button, UINT(GW_CHILD)) {
            button = child
        }

        var fontedRect = RECT()
        GetWindowRect(button, &fontedRect)
        let fontedH = fontedRect.bottom - fontedRect.top

        XCTAssertGreaterThan(fontedH, plainH,
            "Button with .largeTitle should be taller than plain button")
    }

    // MARK: - Command dispatch

    func testCommandHandlerRegistrationAndDispatch() {
        var called = false
        let id = nextControlID()
        registerCommandHandler(controlID: id, action: { called = true })

        let wParam = WPARAM(id)
        XCTAssertTrue(dispatchCommand(wParam: wParam))
        XCTAssertTrue(called)

        unregisterCommandHandler(controlID: id)
        XCTAssertFalse(dispatchCommand(wParam: wParam))
    }

    func testControlIDsAreUnique() {
        let id1 = nextControlID()
        let id2 = nextControlID()
        XCTAssertNotEqual(id1, id2)
    }

    func testButtonClickDispatchesAction() {
        var clicked = false
        let ctx = testContext()
        let hwnd = winRenderView(Button("Test", action: { clicked = true }), in: ctx)
        XCTAssertNotNil(hwnd)

        // D2D flat buttons handle clicks via subclass proc mouse messages.
        // Simulate a click: LBUTTONDOWN sets pressed, LBUTTONUP fires action
        // if the cursor is inside the button rect.
        let lParam = LPARAM(0) // coordinates (0,0) — inside the button
        SendMessageW(hwnd!, UINT(WM_LBUTTONDOWN), 0, lParam)
        SendMessageW(hwnd!, UINT(WM_LBUTTONUP), 0, lParam)
        XCTAssertTrue(clicked, "Button action should fire via WM_LBUTTONDOWN + WM_LBUTTONUP")
    }

    func testDelayedEnvironmentButtonActionUsesCapturedEnvironment() {
        let ctx = testContext()
        let model = DelayedEnvironmentModel()
        let hwnd = winRenderView(DelayedEnvironmentButtonView().environment(model), in: ctx)
        XCTAssertNotNil(hwnd)

        let button = findFlatButton(in: hwnd!, titled: "Increment")
        XCTAssertNotNil(button, "Delayed environment button view should render a flat button leaf")

        let lParam = LPARAM(0)
        SendMessageW(button, UINT(WM_LBUTTONDOWN), 0, lParam)
        SendMessageW(button, UINT(WM_LBUTTONUP), 0, lParam)

        XCTAssertEqual(model.count, 1,
                       "Delayed button action should run with the render-time environment installed")
    }

    // MARK: - Stateful view rendering

    func testStatefulViewCreatesViewHostContainer() {
        let ctx = testContext()
        struct CounterView: View {
            @State var count = 0
            var body: some View {
                Text("Count: \(count)")
            }
        }
        let hwnd = winRenderView(CounterView(), in: ctx)
        XCTAssertNotNil(hwnd, "Stateful view should produce an HWND")

        // The ViewHost container should have a child
        let child = GetWindow(hwnd!, UINT(GW_CHILD))
        XCTAssertNotNil(child, "ViewHost container should contain the rendered body")
    }

    // MARK: - Focus suppression

    func testWin32ViewHostSuppressFocusRestore() {
        let ctx = testContext()
        let host = Win32ViewHost(
            context: ctx,
            buildBody: { ctx in
                winRenderView(Text("test"), in: ctx)
            },
            describeBody: {
                winDescribeView(Text("test"))
            }
        )

        // Initially no suppression
        host.suppressNextFocusRestore()
        // The flag is consumed during rebuild — verify it doesn't crash
        // (We can't fully test focus without a message loop, but we verify
        // the host is functional and doesn't assert/crash)
        let child = host.buildBody(RenderContext(parent: host.container, hInstance: ctx.hInstance))
        if let c = child { host.addChild(c) }
        host.rebuild()
        // If we get here without crash, the suppression path works
    }

    func testWin32ViewHostBuildDescriptorWithTracking() {
        let ctx = testContext()
        let host = Win32ViewHost(
            context: ctx,
            buildBody: { ctx in
                winRenderView(Text("tracked"), in: ctx)
            },
            describeBody: {
                winDescribeView(Text("tracked"))
            }
        )

        let descriptor = host.buildDescriptorWithTracking()

        XCTAssertEqual(descriptor.kind, .text)
        XCTAssertEqual(descriptor.props, .text(Win32TextDescriptor(content: "tracked")))
    }

    func testWin32ViewHostCapturesNestedTextAndColorSlotsAfterRebuild() {
        let ctx = testContext()
        let view = VStack {
            Text("Label").padding(top: 1, bottom: 2, leading: 3, trailing: 4)
            Color(red: 0.2, green: 0.4, blue: 0.6).frame(width: 80, height: 40)
        }

        let host = Win32ViewHost(
            context: ctx,
            buildBody: { ctx in
                winRenderView(view, in: ctx)
            },
            describeBody: {
                winDescribeView(view)
            }
        )

        let child = host.buildBody(RenderContext(parent: host.container, hInstance: ctx.hInstance))
        if let c = child { host.addChild(c) }
        host.rebuild()

        guard let executorRoot = host.retainedExecutorRoot else {
            XCTFail("Expected retained executor root after rebuild")
            return
        }

        XCTAssertEqual(executorRoot.kind, .vStack)
        XCTAssertNil(executorRoot.nativeSlotID)
        XCTAssertEqual(executorRoot.children.count, 2)

        let paddedText = executorRoot.children[0]
        XCTAssertEqual(paddedText.kind, .padding)
        XCTAssertNil(paddedText.nativeSlotID)
        XCTAssertEqual(paddedText.children.count, 1)
        XCTAssertEqual(paddedText.children[0].kind, .text)
        XCTAssertNotNil(paddedText.children[0].nativeSlotID)

        let framedColor = executorRoot.children[1]
        XCTAssertEqual(framedColor.kind, .frame)
        XCTAssertNil(framedColor.nativeSlotID)
        XCTAssertEqual(framedColor.children.count, 1)
        XCTAssertEqual(framedColor.children[0].kind, .color)
        XCTAssertNotNil(framedColor.children[0].nativeSlotID)
    }

    func testWin32ViewHostLeavesUnsupportedWrapperSlotsNil() {
        let ctx = testContext()
        let view = Text("Styled")
            .foregroundColor(.blue)
            .padding(top: 4, bottom: 4, leading: 8, trailing: 8)

        let host = Win32ViewHost(
            context: ctx,
            buildBody: { ctx in
                winRenderView(view, in: ctx)
            },
            describeBody: {
                winDescribeView(view)
            }
        )

        let child = host.buildBody(RenderContext(parent: host.container, hInstance: ctx.hInstance))
        if let c = child { host.addChild(c) }

        guard let executorRoot = host.retainedExecutorRoot else {
            XCTFail("Expected retained executor root after initial build")
            return
        }

        XCTAssertEqual(executorRoot.kind, .padding)
        XCTAssertNil(executorRoot.nativeSlotID)
        XCTAssertEqual(executorRoot.children.count, 1)

        let foreground = executorRoot.children[0]
        XCTAssertEqual(foreground.kind, .foregroundColor)
        XCTAssertNil(foreground.nativeSlotID)
        XCTAssertEqual(foreground.children.count, 1)
        XCTAssertEqual(foreground.children[0].kind, .text)
        XCTAssertNotNil(foreground.children[0].nativeSlotID)
    }

    func testWin32ViewHostMutatesTextInPlaceForSupportedUpdate() {
        let ctx = testContext()
        var content = "Old"
        let host = Win32ViewHost(
            context: ctx,
            buildBody: { ctx in
                winRenderView(Text(content), in: ctx)
            },
            describeBody: {
                winDescribeView(Text(content))
            }
        )

        let child = host.buildBody(RenderContext(parent: host.container, hInstance: ctx.hInstance))
        if let c = child { host.addChild(c) }

        let originalChild = GetWindow(host.container, UINT(GW_CHILD))
        let originalSlot = host.retainedExecutorRoot?.nativeSlotID

        content = "New"
        host.rebuild()

        let rebuiltChild = GetWindow(host.container, UINT(GW_CHILD))
        XCTAssertEqual(originalChild, rebuiltChild)
        XCTAssertEqual(originalSlot, host.retainedExecutorRoot?.nativeSlotID)

        let buffer = UnsafeMutablePointer<WCHAR>.allocate(capacity: 64)
        defer { buffer.deallocate() }
        GetWindowTextW(rebuiltChild!, buffer, 64)
        XCTAssertEqual(String(decodingCString: buffer, as: UTF16.self), "New")
    }

    func testWin32ViewHostMutatesColorInPlaceForSupportedUpdate() {
        let ctx = testContext()
        var fill = Color(red: 0.1, green: 0.2, blue: 0.3)
        let host = Win32ViewHost(
            context: ctx,
            buildBody: { ctx in
                winRenderView(fill, in: ctx)
            },
            describeBody: {
                winDescribeView(fill)
            }
        )

        let child = host.buildBody(RenderContext(parent: host.container, hInstance: ctx.hInstance))
        if let c = child { host.addChild(c) }

        let originalChild = GetWindow(host.container, UINT(GW_CHILD))
        let originalSlot = host.retainedExecutorRoot?.nativeSlotID

        fill = Color(red: 0.8, green: 0.4, blue: 0.2)
        host.rebuild()

        let rebuiltChild = GetWindow(host.container, UINT(GW_CHILD))
        XCTAssertEqual(originalChild, rebuiltChild)
        XCTAssertEqual(originalSlot, host.retainedExecutorRoot?.nativeSlotID)
        XCTAssertEqual(
            winCurrentColorFill(nativeSlotID: host.retainedExecutorRoot!.nativeSlotID!),
            Win32ColorDescriptor(red: 0.8, green: 0.4, blue: 0.2, opacity: 1.0)
        )
    }

    func testWin32ViewHostMutatesMixedTextAndColorLeavesInPlace() {
        let ctx = testContext()
        var title = "Before"
        var swatch = Color(red: 0.2, green: 0.3, blue: 0.4)

        let host = Win32ViewHost(
            context: ctx,
            buildBody: { ctx in
                winRenderView(VStack {
                    Text(title)
                    swatch
                }, in: ctx)
            },
            describeBody: {
                winDescribeView(VStack {
                    Text(title)
                    swatch
                })
            }
        )

        let child = host.buildBody(RenderContext(parent: host.container, hInstance: ctx.hInstance))
        if let c = child { host.addChild(c) }

        let originalRoot = GetWindow(host.container, UINT(GW_CHILD))
        let originalTextSlot = host.retainedExecutorRoot?.children[0].nativeSlotID
        let originalColorSlot = host.retainedExecutorRoot?.children[1].nativeSlotID

        title = "After"
        swatch = Color(red: 0.9, green: 0.1, blue: 0.2)
        host.rebuild()

        let rebuiltRoot = GetWindow(host.container, UINT(GW_CHILD))
        XCTAssertEqual(originalRoot, rebuiltRoot)
        XCTAssertEqual(originalTextSlot, host.retainedExecutorRoot?.children[0].nativeSlotID)
        XCTAssertEqual(originalColorSlot, host.retainedExecutorRoot?.children[1].nativeSlotID)

        let textHwnd = HWND(bitPattern: originalTextSlot!)
        let buffer = UnsafeMutablePointer<WCHAR>.allocate(capacity: 64)
        defer { buffer.deallocate() }
        GetWindowTextW(textHwnd!, buffer, 64)
        XCTAssertEqual(String(decodingCString: buffer, as: UTF16.self), "After")
        XCTAssertEqual(
            winCurrentColorFill(nativeSlotID: originalColorSlot!),
            Win32ColorDescriptor(red: 0.9, green: 0.1, blue: 0.2, opacity: 1.0)
        )
    }

    func testWin32ViewHostFallsBackToFullRebuildForUnsupportedIntent() {
        let ctx = testContext()
        var padding = 4
        let host = Win32ViewHost(
            context: ctx,
            buildBody: { ctx in
                winRenderView(Text("Pad").padding(top: padding, bottom: padding, leading: padding, trailing: padding), in: ctx)
            },
            describeBody: {
                winDescribeView(Text("Pad").padding(top: padding, bottom: padding, leading: padding, trailing: padding))
            }
        )

        let child = host.buildBody(RenderContext(parent: host.container, hInstance: ctx.hInstance))
        if let c = child { host.addChild(c) }

        let originalRoot = GetWindow(host.container, UINT(GW_CHILD))
        let originalTextSlot = host.retainedExecutorRoot?.children[0].nativeSlotID

        padding = 12
        host.rebuild()

        let rebuiltRoot = GetWindow(host.container, UINT(GW_CHILD))
        XCTAssertNotEqual(originalRoot, rebuiltRoot)
        XCTAssertNotEqual(originalTextSlot, host.retainedExecutorRoot?.children[0].nativeSlotID)
    }

    // MARK: - Win32Backend

    func testWin32BackendInstantiates() {
        _ = Win32Backend()
    }

    // MARK: - Color view

    func testColorViewCreatesHWND() {
        let ctx = testContext()
        let hwnd = winRenderView(Color.red, in: ctx)
        XCTAssertNotNil(hwnd)
    }

    // MARK: - ZStack

    func testZStackCreatesOverlaidChildren() {
        let ctx = testContext()
        let hwnd = winRenderView(ZStack {
            Color.blue
            Text("Over")
        }, in: ctx)
        XCTAssertNotNil(hwnd)

        var count = 0
        var child = GetWindow(hwnd!, UINT(GW_CHILD))
        while child != nil {
            count += 1
            child = GetWindow(child!, UINT(GW_HWNDNEXT))
        }
        XCTAssertEqual(count, 2, "ZStack with 2 children should have 2 child HWNDs")
    }

    // MARK: - TextField

    func testTextFieldCreatesEditControl() {
        let ctx = testContext()
        let binding = Binding<String>(get: { "hello" }, set: { _ in })
        let hwnd = winRenderView(TextField("Placeholder", text: binding), in: ctx)
        XCTAssertNotNil(hwnd)
        XCTAssertEqual(className(of: hwnd!), "Edit", "TextField should create a Win32 EDIT control")
    }

    func testTextFieldInitialText() {
        let ctx = testContext()
        let binding = Binding<String>(get: { "initial" }, set: { _ in })
        let hwnd = winRenderView(TextField("", text: binding), in: ctx)!

        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: 64)
        defer { buf.deallocate() }
        GetWindowTextW(hwnd, buf, 64)
        let text = String(decodingCString: buf, as: UTF16.self)
        XCTAssertEqual(text, "initial")
    }

    func testTextFieldBindingUpdatesOnChange() {
        let ctx = testContext()
        var value = "start"
        let binding = Binding<String>(get: { value }, set: { value = $0 })
        let hwnd = winRenderView(TextField("", text: binding), in: ctx)!

        // Simulate user typing by setting the edit text and sending EN_CHANGE
        let newText: [WCHAR] = Array("typed".utf16) + [0]
        _ = newText.withUnsafeBufferPointer { ptr in
            SetWindowTextW(hwnd, ptr.baseAddress!)
        }
        // EN_CHANGE is sent to the parent via WM_COMMAND
        // The SubclassHandler on the edit control intercepts this
        let controlID = WPARAM(GetDlgCtrlID(hwnd))
        let enChange = WPARAM(controlID | (WPARAM(EN_CHANGE) << 16))
        SendMessageW(hwnd, UINT(WM_COMMAND), enChange, LPARAM(Int(bitPattern: hwnd)))

        XCTAssertEqual(value, "typed", "Binding should update when EDIT text changes")
    }

    func testTextFieldPlaceholder() {
        let ctx = testContext()
        let binding = Binding<String>(get: { "" }, set: { _ in })
        let hwnd = winRenderView(TextField("Enter name", text: binding), in: ctx)!

        // EM_GETCUEBANNER retrieves the placeholder text
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: 64)
        defer { buf.deallocate() }
        let result = SendMessageW(hwnd, UINT(EM_GETCUEBANNER), WPARAM(UInt(bitPattern: buf)), 64)
        if result != 0 {
            let placeholder = String(decodingCString: buf, as: UTF16.self)
            XCTAssertEqual(placeholder, "Enter name")
        }
        // Note: EM_GETCUEBANNER may not be available on all Windows versions,
        // so we don't fail if it returns 0
    }

    func testTextFieldHasTabStop() {
        let ctx = testContext()
        let binding = Binding<String>(get: { "" }, set: { _ in })
        let hwnd = winRenderView(TextField("", text: binding), in: ctx)!

        let style = win32_GetWindowLongPtrW(hwnd, GWL_STYLE)
        XCTAssertNotEqual(style & LONG_PTR(WS_TABSTOP), 0,
                          "TextField should have WS_TABSTOP for keyboard navigation")
    }

    // MARK: - FocusedView (@FocusState<Bool>)

    func testFocusedViewCreatesHWND() {
        let ctx = testContext()
        let binding = Binding<String>(get: { "" }, set: { _ in })
        let focusState = FocusState<Bool>()

        let view = TextField("", text: binding).focused(focusState)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd, "FocusedView should produce an HWND")
        XCTAssertEqual(className(of: hwnd!), "Edit", "FocusedView wrapping TextField should still be an Edit")
    }

    func testFocusedViewUpdatesStateOnFocus() {
        let ctx = testContext()
        let binding = Binding<String>(get: { "" }, set: { _ in })
        let focus = FocusState<Bool>()

        let view = TextField("", text: binding).focused(focus)
        let hwnd = winRenderView(view, in: ctx)!

        XCTAssertEqual(focus.wrappedValue, false, "Initially not focused")

        // Simulate gaining focus
        SendMessageW(hwnd, UINT(WM_SETFOCUS), 0, 0)
        // The subclass proc fires onGainFocus → storage.setValue(true)
        // But since setValue only triggers rebuild when programmatic, we
        // check the storage value directly
        XCTAssertEqual(focus.storage.value, true, "@FocusState should be true after WM_SETFOCUS")

        // Simulate losing focus
        SendMessageW(hwnd, UINT(WM_KILLFOCUS), 0, 0)
        XCTAssertEqual(focus.storage.value, false, "@FocusState should be false after WM_KILLFOCUS")
    }

    // MARK: - FocusedEqualsView (@FocusState<Value?>)

    func testMultipleFocusedFieldsShareStorage() {
        let ctx = testContext()
        enum Field: Hashable { case name, email }
        let focus = FocusState<Field?>()

        let nameBinding = Binding<String>(get: { "" }, set: { _ in })
        let emailBinding = Binding<String>(get: { "" }, set: { _ in })

        let nameField = TextField("Name", text: nameBinding).focused(focus, equals: .name)
        let emailField = TextField("Email", text: emailBinding).focused(focus, equals: .email)

        let nameHwnd = winRenderView(nameField, in: ctx)!
        let emailHwnd = winRenderView(emailField, in: ctx)!

        // Initially no focus
        XCTAssertNil(focus.storage.value as Any?)

        // Focus name field
        SendMessageW(nameHwnd, UINT(WM_SETFOCUS), 0, 0)
        XCTAssertEqual(focus.storage.value, .name, "Focusing name field should set storage to .name")

        // Focus email field (name loses focus first)
        SendMessageW(nameHwnd, UINT(WM_KILLFOCUS), 0, 0)
        SendMessageW(emailHwnd, UINT(WM_SETFOCUS), 0, 0)
        XCTAssertEqual(focus.storage.value, .email, "Focusing email field should set storage to .email")

        // Lose focus entirely
        SendMessageW(emailHwnd, UINT(WM_KILLFOCUS), 0, 0)
        XCTAssertNil(focus.storage.value as Any?, "Losing focus should clear storage to nil")
    }

    func testFocusedEqualsDoesNotClearWhenOtherFieldTakesFocus() {
        let ctx = testContext()
        enum Field: Hashable { case a, b }
        let focus = FocusState<Field?>()

        let bindingA = Binding<String>(get: { "" }, set: { _ in })
        let bindingB = Binding<String>(get: { "" }, set: { _ in })

        let fieldA = TextField("A", text: bindingA).focused(focus, equals: .a)
        let fieldB = TextField("B", text: bindingB).focused(focus, equals: .b)

        let hwndA = winRenderView(fieldA, in: ctx)!
        let hwndB = winRenderView(fieldB, in: ctx)!

        // Focus A
        SendMessageW(hwndA, UINT(WM_SETFOCUS), 0, 0)
        XCTAssertEqual(focus.storage.value, .a)

        // B gets focus — A's onLoseFocus fires, but by then storage is .a
        // which matches A, so it clears. Then B's onGainFocus sets .b
        SendMessageW(hwndA, UINT(WM_KILLFOCUS), 0, 0)
        SendMessageW(hwndB, UINT(WM_SETFOCUS), 0, 0)
        XCTAssertEqual(focus.storage.value, .b,
                       "Storage should be .b, not nil — B's gain should override A's clear")
    }

    // MARK: - Input state preservation

    func testSaveRestoreEditCursorPosition() {
        let ctx = testContext()
        let host = Win32ViewHost(
            context: ctx,
            buildBody: { ctx in
                let binding = Binding<String>(get: { "Hello World" }, set: { _ in })
                return winRenderView(TextField("", text: binding), in: ctx)
            },
            describeBody: {
                Win32DescriptorNode(kind: .composite, typeName: "TextFieldHost")
            }
        )

        let child = host.buildBody(RenderContext(parent: host.container, hInstance: ctx.hInstance))
        if let c = child { host.addChild(c) }

        // Find the Edit control and set cursor to position 5
        var edits: [HWND] = []
        collectEditControls(in: host.container, into: &edits)
        guard let edit = edits.first else {
            XCTFail("Should have an Edit control")
            return
        }
        SendMessageW(edit, UINT(EM_SETSEL), 5, 5)

        // Save state
        let snapshot = saveInputState(in: host.container)
        XCTAssertEqual(snapshot.editStates.count, 1)
        XCTAssertEqual(snapshot.editStates[0].selStart, 5)
        XCTAssertEqual(snapshot.editStates[0].selEnd, 5)
    }

    func testMultipleEditsCursorPreservation() {
        let ctx = testContext()

        // Create two TextFields in a VStack
        let binding1 = Binding<String>(get: { "First" }, set: { _ in })
        let binding2 = Binding<String>(get: { "Second" }, set: { _ in })
        let hwnd = winRenderView(VStack {
            TextField("A", text: binding1)
            TextField("B", text: binding2)
        }, in: ctx)!

        // Find all Edit controls
        var edits: [HWND] = []
        collectEditControls(in: hwnd, into: &edits)
        XCTAssertEqual(edits.count, 2, "Should have 2 Edit controls")

        // Set different cursor positions
        SendMessageW(edits[0], UINT(EM_SETSEL), 3, 3) // cursor at position 3
        SendMessageW(edits[1], UINT(EM_SETSEL), 1, 4) // selection from 1 to 4

        // Save state
        let snapshot = saveInputState(in: hwnd)
        XCTAssertEqual(snapshot.editStates.count, 2)
        XCTAssertEqual(snapshot.editStates[0].selStart, 3)
        XCTAssertEqual(snapshot.editStates[0].selEnd, 3)
        XCTAssertEqual(snapshot.editStates[1].selStart, 1)
        XCTAssertEqual(snapshot.editStates[1].selEnd, 4)
    }

    func testSuppressFocusDoesNotSuppressEditState() {
        let ctx = testContext()
        let host = Win32ViewHost(
            context: ctx,
            buildBody: { ctx in
                let binding = Binding<String>(get: { "Test" }, set: { _ in })
                return winRenderView(TextField("", text: binding), in: ctx)
            },
            describeBody: {
                Win32DescriptorNode(kind: .composite, typeName: "TextFieldHost")
            }
        )

        let child = host.buildBody(RenderContext(parent: host.container, hInstance: ctx.hInstance))
        if let c = child { host.addChild(c) }

        // Set cursor position
        var edits: [HWND] = []
        collectEditControls(in: host.container, into: &edits)
        if let edit = edits.first {
            SetFocus(edit)
            SendMessageW(edit, UINT(EM_SETSEL), 2, 2)
        }

        // Suppress focus restore and rebuild
        host.suppressNextFocusRestore()
        host.rebuild()

        // After rebuild, Edit cursor should still be restored even though focus was suppressed
        var newEdits: [HWND] = []
        collectEditControls(in: host.container, into: &newEdits)
        if let edit = newEdits.first {
            let sel = SendMessageW(edit, UINT(EM_GETSEL), 0, 0)
            let selStart = Int(win32_LOWORD(DWORD_PTR(sel)))
            XCTAssertEqual(selStart, 2,
                "Edit cursor should be preserved even when focus restore is suppressed")
        }
    }
    // MARK: - Gesture views

    func testTapGestureViewCreatesHWND() {
        let ctx = testContext()
        let view = Text("Tap me").onTapGesture { }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)
    }

    func testTapGestureFiresOnClick() {
        let ctx = testContext()
        var tapped = false
        let hwnd = winRenderView(Text("Tap").onTapGesture { tapped = true }, in: ctx)!

        // Simulate click: LBUTTONDOWN then LBUTTONUP
        SendMessageW(hwnd, UINT(WM_LBUTTONDOWN), 0, 0)
        SendMessageW(hwnd, UINT(WM_LBUTTONUP), 0, 0)
        XCTAssertTrue(tapped, "Tap gesture should fire on mouse click")
    }

    func testLongPressGestureViewCreatesHWND() {
        let ctx = testContext()
        let view = Text("Hold me").onLongPressGesture { }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)
    }

    func testDragGestureViewCreatesHWND() {
        let ctx = testContext()
        let view = Text("Drag me").onDrag(onChanged: { _ in }, onEnded: { _ in })
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)
    }

    func testDragGestureFiresOnChanged() {
        let ctx = testContext()
        var lastTranslation: (width: Double, height: Double)?
        let hwnd = winRenderView(
            Text("Drag").onDrag(
                onChanged: { value in lastTranslation = value.translation },
                onEnded: nil
            ),
            in: ctx
        )!

        // Simulate drag: LBUTTONDOWN at (10,10), MOUSEMOVE to (30,20)
        let startLP = LPARAM(Int16(10)) | (LPARAM(Int16(10)) << 16)
        let moveLP = LPARAM(Int16(30)) | (LPARAM(Int16(20)) << 16)
        SendMessageW(hwnd, UINT(WM_LBUTTONDOWN), 0, startLP)
        SendMessageW(hwnd, UINT(WM_MOUSEMOVE), 0, moveLP)

        XCTAssertNotNil(lastTranslation)
        XCTAssertEqual(lastTranslation!.width, 20, accuracy: 0.1)
        XCTAssertEqual(lastTranslation!.height, 10, accuracy: 0.1)

        // Release
        SendMessageW(hwnd, UINT(WM_LBUTTONUP), 0, moveLP)
    }

    func testTapGestureRequiresDownThenUp() {
        let ctx = testContext()
        var tapped = false
        let hwnd = winRenderView(
            Text("Tap").onTapGesture { tapped = true },
            in: ctx
        )!

        // Mouse-down alone should NOT fire
        SendMessageW(hwnd, UINT(WM_LBUTTONDOWN), 0, 0)
        XCTAssertFalse(tapped, "Tap should not fire on mouse-down alone")

        // Mouse-up after mouse-down fires the tap
        SendMessageW(hwnd, UINT(WM_LBUTTONUP), 0, 0)
        XCTAssertTrue(tapped, "Tap should fire on mouse-up after mouse-down")
    }

    func testTapGestureIgnoresStrayMouseUp() {
        let ctx = testContext()
        var tapped = false
        let hwnd = winRenderView(
            Text("Tap").onTapGesture { tapped = true },
            in: ctx
        )!

        // Stray mouse-up without preceding mouse-down should NOT fire
        SendMessageW(hwnd, UINT(WM_LBUTTONUP), 0, 0)
        XCTAssertFalse(tapped, "Stray WM_LBUTTONUP without press should not fire tap")
    }

    func testDragGestureFiresOnEnded() {
        let ctx = testContext()
        var ended = false
        let hwnd = winRenderView(
            Text("Drag").onDrag(onChanged: nil, onEnded: { _ in ended = true }),
            in: ctx
        )!

        // Must exceed minimumDistance (default 10) before onEnded fires
        let startLP = LPARAM(Int16(5)) | (LPARAM(Int16(5)) << 16)
        let moveLP = LPARAM(Int16(50)) | (LPARAM(Int16(50)) << 16)
        SendMessageW(hwnd, UINT(WM_LBUTTONDOWN), 0, startLP)
        SendMessageW(hwnd, UINT(WM_MOUSEMOVE), 0, moveLP)  // exceeds threshold
        SendMessageW(hwnd, UINT(WM_LBUTTONUP), 0, moveLP)
        XCTAssertTrue(ended, "Drag gesture should fire onEnded after exceeding minimumDistance")
    }

    func testDragGestureOnChangedUsesCapturedEnvironment() {
        let ctx = testContext()
        let model = DelayedEnvironmentModel()
        let hwnd = winRenderView(DelayedEnvironmentDragChangedView().environment(model), in: ctx)!

        guard let staticHwnd = collectStaticLabels(in: hwnd).first else {
            XCTFail("Drag gesture onChanged environment test should render a STATIC control")
            return
        }

        let startLP = LPARAM(Int16(10)) | (LPARAM(Int16(10)) << 16)
        let moveLP = LPARAM(Int16(30)) | (LPARAM(Int16(20)) << 16)
        SendMessageW(staticHwnd, UINT(WM_LBUTTONDOWN), 0, startLP)
        SendMessageW(staticHwnd, UINT(WM_MOUSEMOVE), 0, moveLP)

        XCTAssertEqual(model.count, 1,
                       "Drag gesture onChanged should run with the render-time environment installed")

        SendMessageW(staticHwnd, UINT(WM_LBUTTONUP), 0, moveLP)
    }

    func testDragGestureOnEndedUsesCapturedEnvironment() {
        let ctx = testContext()
        let model = DelayedEnvironmentModel()
        let hwnd = winRenderView(DelayedEnvironmentDragEndedView().environment(model), in: ctx)!

        guard let staticHwnd = collectStaticLabels(in: hwnd).first else {
            XCTFail("Drag gesture onEnded environment test should render a STATIC control")
            return
        }

        let startLP = LPARAM(Int16(5)) | (LPARAM(Int16(5)) << 16)
        let moveLP = LPARAM(Int16(50)) | (LPARAM(Int16(50)) << 16)
        SendMessageW(staticHwnd, UINT(WM_LBUTTONDOWN), 0, startLP)
        SendMessageW(staticHwnd, UINT(WM_MOUSEMOVE), 0, moveLP)
        SendMessageW(staticHwnd, UINT(WM_LBUTTONUP), 0, moveLP)

        XCTAssertEqual(model.count, 1,
                       "Drag gesture onEnded should run with the render-time environment installed")
    }

    func testTapGestureFiresThroughNestedContainers() {
        let ctx = testContext()
        var tapped = false
        // Gesture on outer VStack, click target is Text inside padding inside frame
        let view = VStack {
            Text("Deep")
                .padding(8)
                .frame(width: 100, height: 50)
        }.onTapGesture { tapped = true }

        let hwnd = winRenderView(view, in: ctx)!

        // Find the deepest STATIC (Text) control
        func findDeepestStatic(_ parent: HWND) -> HWND? {
            var child = GetWindow(parent, UINT(GW_CHILD))
            while let c = child {
                if let found = findDeepestStatic(c) { return found }
                if className(of: c) == "Static" { return c }
                child = GetWindow(c, UINT(GW_HWNDNEXT))
            }
            return nil
        }

        guard let staticHwnd = findDeepestStatic(hwnd) else {
            XCTFail("Should find a STATIC control in the nested hierarchy")
            return
        }

        // With recursive subclassing, the tap gesture proc is installed on every
        // descendant HWND including this deeply nested STATIC. A full
        // mouse-down + mouse-up sequence on it fires the shared handler.
        SendMessageW(staticHwnd, UINT(WM_LBUTTONDOWN), 0, 0)
        SendMessageW(staticHwnd, UINT(WM_LBUTTONUP), 0, 0)
        XCTAssertTrue(tapped, "Tap gesture should fire on deeply nested descendant via recursive subclassing")
    }

    func testTapGestureUsesCapturedEnvironment() {
        let ctx = testContext()
        let model = DelayedEnvironmentModel()
        let hwnd = winRenderView(DelayedEnvironmentTapGestureView().environment(model), in: ctx)!

        guard let staticHwnd = collectStaticLabels(in: hwnd).first else {
            XCTFail("Tap gesture environment test should render a STATIC control")
            return
        }

        SendMessageW(staticHwnd, UINT(WM_LBUTTONDOWN), 0, 0)
        SendMessageW(staticHwnd, UINT(WM_LBUTTONUP), 0, 0)
        XCTAssertEqual(model.count, 1,
                       "Tap gesture should run with the render-time environment installed")
    }

    func testLongPressGestureUsesCapturedEnvironment() {
        let ctx = testContext()
        let model = DelayedEnvironmentModel()
        let hwnd = winRenderView(DelayedEnvironmentLongPressGestureView().environment(model), in: ctx)!

        guard let staticHwnd = collectStaticLabels(in: hwnd).first else {
            XCTFail("Long press environment test should render a STATIC control")
            return
        }

        SendMessageW(staticHwnd, UINT(WM_LBUTTONDOWN), 0, 0)
        pumpWindowMessages(for: staticHwnd)
        XCTAssertEqual(model.count, 1,
                       "Long press gesture should run with the render-time environment installed")
    }
    // MARK: - Phase 3 views

    func testToggleCreatesCheckbox() {
        let ctx = testContext()
        let binding = Binding<Bool>(get: { false }, set: { _ in })
        let hwnd = winRenderView(Toggle("Dark Mode", isOn: binding), in: ctx)
        XCTAssertNotNil(hwnd)
        XCTAssertEqual(className(of: hwnd!), "Button", "Toggle should create a Button control")
    }

    func testToggleInitialState() {
        let ctx = testContext()
        let binding = Binding<Bool>(get: { true }, set: { _ in })
        let hwnd = winRenderView(Toggle("On", isOn: binding), in: ctx)!
        let checked = SendMessageW(hwnd, UINT(BM_GETCHECK), 0, 0)
        XCTAssertEqual(checked, LRESULT(BST_CHECKED), "Toggle with true binding should be checked")
    }

    func testToggleClickUpdatesBinding() {
        let ctx = testContext()
        var value = false
        let binding = Binding<Bool>(get: { value }, set: { value = $0 })
        let hwnd = winRenderView(Toggle("Test", isOn: binding), in: ctx)!

        // Simulate click: set check state then send BN_CLICKED via WM_COMMAND
        SendMessageW(hwnd, UINT(BM_SETCHECK), WPARAM(BST_CHECKED), 0)
        let controlID = WPARAM(GetDlgCtrlID(hwnd))
        let handled = dispatchCommand(wParam: controlID)
        XCTAssertTrue(handled)
        XCTAssertTrue(value, "Toggle click should set binding to true")
    }

    func testSliderCreatesD2DSurface() {
        let ctx = testContext()
        let binding = Binding<Double>(get: { 0.5 }, set: { _ in })
        let hwnd = winRenderView(Slider(value: binding), in: ctx)
        XCTAssertNotNil(hwnd)
        // D2D slider renders as a SwiftUID2DSurface HWND
        XCTAssertEqual(className(of: hwnd!), "SwiftUID2DSurface")
        var rect = RECT()
        GetWindowRect(hwnd!, &rect)
        XCTAssertGreaterThan(rect.right - rect.left, 0)
    }

    func testScrollViewCreatesContainer() {
        let ctx = testContext()
        let hwnd = winRenderView(ScrollView { Text("scrollable") }, in: ctx)
        XCTAssertNotNil(hwnd)
        XCTAssertEqual(className(of: hwnd!), "SwiftUIScrollView")
    }

    func testListCreatesScrollView() {
        let ctx = testContext()
        let hwnd = winRenderView(List {
            ForEach(0..<3) { i in Text("Item \(i)") }
        }, in: ctx)
        XCTAssertNotNil(hwnd)
    }

    func testListRowsAreLeadingAligned() {
        let ctx = testContext()
        let hwnd = winRenderView(List {
            Text("A")
            Text("A much longer list row")
        }, in: ctx)!
        // Widen the list well past its rows so centering would be visible.
        SetWindowPos(hwnd, nil, 0, 0, 400, 200, UINT(SWP_NOZORDER | SWP_NOMOVE))

        var lefts: [Int32] = []
        func collect(_ h: HWND) {
            if className(of: h) == "Static" {
                var r = RECT()
                GetWindowRect(h, &r)
                lefts.append(r.left)
            }
            var child = GetWindow(h, UINT(GW_CHILD))
            while let c = child {
                collect(c)
                child = GetWindow(c, UINT(GW_HWNDNEXT))
            }
        }
        collect(hwnd)
        XCTAssertEqual(lefts.count, 2)
        XCTAssertEqual(Set(lefts).count, 1, "List rows of different widths should share a leading edge")
    }

    func testImageCreatesSystemIcon() {
        let ctx = testContext()
        let hwnd = winRenderView(Image(systemName: "gear"), in: ctx)
        XCTAssertNotNil(hwnd)
        // System icon renders as a container with an icon child, not text fallback
        var rect = RECT()
        GetWindowRect(hwnd!, &rect)
        let w = rect.right - rect.left
        let h = rect.bottom - rect.top
        XCTAssertGreaterThan(w, 0)
        XCTAssertGreaterThan(h, 0)
    }

    // MARK: - Phase 4A views

    func testSecureFieldCreatesPasswordEdit() {
        let ctx = testContext()
        let binding = Binding<String>(get: { "" }, set: { _ in })
        let hwnd = winRenderView(SecureField("Password", text: binding), in: ctx)
        XCTAssertNotNil(hwnd)
        XCTAssertEqual(className(of: hwnd!), "Edit")
        let style = win32_GetWindowLongPtrW(hwnd!, GWL_STYLE)
        XCTAssertNotEqual(style & LONG_PTR(ES_PASSWORD), 0, "SecureField should have ES_PASSWORD")
    }

    func testTextEditorCreatesMultilineEdit() {
        let ctx = testContext()
        let binding = Binding<String>(get: { "hello\nworld" }, set: { _ in })
        let hwnd = winRenderView(TextEditor(text: binding), in: ctx)
        XCTAssertNotNil(hwnd)
        XCTAssertEqual(className(of: hwnd!), "Edit")
        let style = win32_GetWindowLongPtrW(hwnd!, GWL_STYLE)
        XCTAssertNotEqual(style & LONG_PTR(ES_MULTILINE), 0, "TextEditor should have ES_MULTILINE")
    }

    func testStepperCreatesContainer() {
        let ctx = testContext()
        let binding = Binding<Double>(get: { 5 }, set: { _ in })
        let hwnd = winRenderView(Stepper("Count", value: binding), in: ctx)
        XCTAssertNotNil(hwnd)
        // Should have children: label, value, -, +
        var count = 0
        var child = GetWindow(hwnd!, UINT(GW_CHILD))
        while child != nil {
            count += 1
            child = GetWindow(child!, UINT(GW_HWNDNEXT))
        }
        XCTAssertGreaterThanOrEqual(count, 3, "Stepper should have label + value + buttons")
    }

    func testProgressViewCreatesBar() {
        let ctx = testContext()
        let hwnd = winRenderView(ProgressView(value: 0.5), in: ctx)
        XCTAssertNotNil(hwnd)
    }

    func testLabelCreatesStatic() {
        let ctx = testContext()
        let hwnd = winRenderView(Label("Settings", systemImage: "gear"), in: ctx)
        XCTAssertNotNil(hwnd)
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: 64)
        defer { buf.deallocate() }
        GetWindowTextW(hwnd!, buf, 64)
        let text = String(decodingCString: buf, as: UTF16.self)
        XCTAssertEqual(text, "[gear] Settings")
    }

    func testLinkCreatesButton() {
        let ctx = testContext()
        let hwnd = winRenderView(Link("Visit", destination: "https://example.com"), in: ctx)
        XCTAssertNotNil(hwnd)
        XCTAssertEqual(className(of: hwnd!), "SwiftUID2DSurface")
    }

    func testNavigationLinkDelayedPushUsesCapturedEnvironment() {
        let ctx = testContext()
        let model = DelayedEnvironmentModel(count: 7)
        let view = NavigationStack {
            NavigationLink("Go", title: "Detail") {
                DelayedEnvironmentDestinationView()
            }
        }
        .environment(model)

        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        let goButton = findFlatButton(in: hwnd!, titled: "Go")
        XCTAssertNotNil(goButton, "NavigationStack should render a flat button for the link label")

        let lParam = LPARAM(0)
        SendMessageW(goButton, UINT(WM_LBUTTONDOWN), 0, lParam)
        SendMessageW(goButton, UINT(WM_LBUTTONUP), 0, lParam)

        let texts = collectStaticLabels(in: hwnd!).map { windowText(of: $0) }
        XCTAssertTrue(texts.contains("Destination Count: 7"),
                      "Delayed NavigationLink push should preserve the injected environment for the destination")
    }

    func testMenuItemCommandDispatchUsesCapturedEnvironment() {
        let previousEnv = getCurrentEnvironment()
        defer { setCurrentEnvironment(previousEnv) }

        let model = DelayedEnvironmentModel()
        var renderEnv = previousEnv
        renderEnv.setObject(model)
        setCurrentEnvironment(renderEnv)

        // The action reads the model through the host's @Environment at
        // dispatch time, so it only succeeds if the render-time environment
        // is reinstalled for the command.
        let host = DelayedEnvironmentMenuHostView()
        let elements: [MenuElement] = MenuBuilder.buildExpression(
            MenuItem("Increment") { host.model.count += 1 })
        guard let hMenu = CreatePopupMenu() else {
            return XCTFail("Expected popup menu creation to succeed in test harness")
        }
        defer { DestroyMenu(hMenu) }

        var nextMenuID: UINT = 50000
        var actions: [UINT: () -> Void] = [:]
        winPopulateMenu(hMenu, elements: elements, nextMenuID: &nextMenuID, actions: &actions)

        guard let itemAction = actions[50000] else {
            return XCTFail("Expected first menu item action to be registered through winPopulateMenu")
        }

        let controlID: WORD = 50000
        registerCommandHandler(controlID: controlID, action: itemAction)
        defer { unregisterCommandHandler(controlID: controlID) }

        setCurrentEnvironment(previousEnv)

        XCTAssertTrue(dispatchCommand(wParam: WPARAM(controlID)))
        XCTAssertEqual(model.count, 1,
                       "Menu item command dispatch should run with the render-time environment installed")
    }

    // MARK: - Phase 4B modifiers

    func testOnAppearFiresAction() {
        let ctx = testContext()
        // onAppear defers via runOnMainThread — in tests without a message
        // loop, just verify it renders without crash
        let hwnd = winRenderView(Text("appear").onAppear { }, in: ctx)
        XCTAssertNotNil(hwnd)
    }

    func testOnAppearUsesCapturedEnvironment() {
        let ctx = testContext()
        let model = DelayedEnvironmentModel()
        let hwnd = winRenderView(DelayedEnvironmentOnAppearView().environment(model), in: ctx)
        XCTAssertNotNil(hwnd)

        let root = findRootWindow(from: hwnd!)
        pumpInvokeMessages(for: root)

        XCTAssertEqual(model.count, 1,
                       "Deferred onAppear should run with the render-time environment installed")
    }

    func testOnDisappearRendersContent() {
        let ctx = testContext()
        let hwnd = winRenderView(Text("disappear").onDisappear { }, in: ctx)
        XCTAssertNotNil(hwnd)
    }

    func testOnDisappearUsesCapturedEnvironment() {
        let ctx = testContext()
        let model = DelayedEnvironmentModel()
        let hwnd = winRenderView(DelayedEnvironmentOnDisappearView().environment(model), in: ctx)
        XCTAssertNotNil(hwnd)

        XCTAssertTrue(DestroyWindow(hwnd))
        XCTAssertEqual(model.count, 1,
                       "Deferred onDisappear should run with the render-time environment installed")
    }

    func testDisclosureGroupUsesCapturedEnvironmentForExpansionCallback() {
        let ctx = testContext()
        let model = DelayedEnvironmentModel()
        let hwnd = winRenderView(DelayedEnvironmentDisclosureGroupView().environment(model), in: ctx)
        XCTAssertNotNil(hwnd)

        var buttons: [HWND] = []
        collectButtonControls(in: hwnd!, into: &buttons)
        XCTAssertEqual(buttons.count, 1, "DisclosureGroup should render one native button")
        guard let button = buttons.first else { return }

        let controlID = WPARAM(GetDlgCtrlID(button))
        XCTAssertTrue(dispatchCommand(wParam: controlID))
        XCTAssertEqual(model.count, 1,
                       "DisclosureGroup expansion callback should run with the render-time environment installed")
    }

    func testOverlayRendersContentAndOverlay() {
        let ctx = testContext()
        let hwnd = winRenderView(
            Text("base").overlay(alignment: .center) { Text("top") },
            in: ctx
        )
        XCTAssertNotNil(hwnd)
        var count = 0
        var child = GetWindow(hwnd!, UINT(GW_CHILD))
        while child != nil {
            count += 1
            child = GetWindow(child!, UINT(GW_HWNDNEXT))
        }
        XCTAssertEqual(count, 2, "Overlay should have base content + overlay child")
    }

    func testSectionRendersWithHeader() {
        let ctx = testContext()
        let hwnd = winRenderView(Section("Settings") { Text("Content") }, in: ctx)
        XCTAssertNotNil(hwnd)
    }

    func testFormRendersContent() {
        let ctx = testContext()
        let hwnd = winRenderView(Form { Text("Field") }, in: ctx)
        XCTAssertNotNil(hwnd)
    }

    func testTabViewCreatesButtonBar() {
        let ctx = testContext()
        let hwnd = winRenderView(TabView {
            Tab("Tab 1") { Text("Page 1") }
            Tab("Tab 2") { Text("Page 2") }
        }, in: ctx)
        XCTAssertNotNil(hwnd)
        var count = 0
        var child = GetWindow(hwnd!, UINT(GW_CHILD))
        while child != nil {
            count += 1
            child = GetWindow(child!, UINT(GW_HWNDNEXT))
        }
        XCTAssertGreaterThanOrEqual(count, 4, "TabView with 2 tabs should have buttons + pages")
    }

    func testTabViewSwitchesPages() {
        let ctx = testContext()
        let hwnd = winRenderView(TabView {
            Tab("Tab 1") { Text("Page 1") }
            Tab("Tab 2") { Text("Page 2") }
        }, in: ctx)!

        // Find tab buttons (Button class) and get second tab's control ID
        var buttons: [HWND] = []
        var child = GetWindow(hwnd, UINT(GW_CHILD))
        while let c = child {
            if className(of: c) == "Button" {
                buttons.append(c)
            }
            child = GetWindow(c, UINT(GW_HWNDNEXT))
        }
        XCTAssertEqual(buttons.count, 2, "Should have 2 tab buttons")
        guard buttons.count == 2 else { return }

        // Click tab 2 — should not crash and should dispatch
        let tab2ID = WPARAM(GetDlgCtrlID(buttons[1]))
        let handled = dispatchCommand(wParam: tab2ID)
        XCTAssertTrue(handled, "Tab 2 button should have a registered command handler")
    }

    // MARK: - Safe area

    func testIgnoresSafeAreaPassthrough() {
        let ctx = testContext()
        let view = Text("Hello").ignoresSafeArea()
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // Should produce the same HWND as rendering Text directly (passthrough)
        let buf = UnsafeMutablePointer<WCHAR>.allocate(capacity: 64)
        defer { buf.deallocate() }
        GetWindowTextW(hwnd!, buf, 64)
        let text = String(decodingCString: buf, as: UTF16.self)
        XCTAssertEqual(text, "Hello")
    }

    func testSafeAreaInsetTopReservesSpace() {
        let ctx = testContext()
        let view = Text("Content")
            .safeAreaInset(edge: .top) { Text("Top Bar") }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // Container should have two children: content and inset
        let child1 = GetWindow(hwnd!, UINT(GW_CHILD))
        XCTAssertNotNil(child1)
        let child2 = GetWindow(child1!, UINT(GW_HWNDNEXT))
        XCTAssertNotNil(child2)

        // Container height should be sum of both children (no spacing)
        var containerRect = RECT()
        GetWindowRect(hwnd!, &containerRect)
        let containerH = containerRect.bottom - containerRect.top
        XCTAssertGreaterThan(containerH, 0)

        var r1 = RECT()
        var r2 = RECT()
        GetWindowRect(child1!, &r1)
        GetWindowRect(child2!, &r2)
        let h1 = r1.bottom - r1.top
        let h2 = r2.bottom - r2.top
        XCTAssertEqual(containerH, h1 + h2)
    }

    func testSafeAreaInsetBottomReservesSpace() {
        let ctx = testContext()
        let view = Text("Content")
            .safeAreaInset(edge: .bottom) { Text("Bottom Bar") }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        var containerRect = RECT()
        GetWindowRect(hwnd!, &containerRect)
        let containerH = containerRect.bottom - containerRect.top
        XCTAssertGreaterThan(containerH, 0)
    }

    func testSafeAreaInsetLeadingReservesSpace() {
        let ctx = testContext()
        let view = Text("Content")
            .safeAreaInset(edge: .leading) { Text("Side") }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        var containerRect = RECT()
        GetWindowRect(hwnd!, &containerRect)
        let containerW = containerRect.right - containerRect.left
        XCTAssertGreaterThan(containerW, 0)
    }

    func testSafeAreaInsetTrailingReservesSpace() {
        let ctx = testContext()
        let view = Text("Content")
            .safeAreaInset(edge: .trailing) { Text("Side") }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        var containerRect = RECT()
        GetWindowRect(hwnd!, &containerRect)
        let containerW = containerRect.right - containerRect.left
        XCTAssertGreaterThan(containerW, 0)
    }

    func testSafeAreaInsetWithSpacing() {
        let ctx = testContext()
        let view = Text("Content")
            .safeAreaInset(edge: .top, spacing: 10) { Text("Top") }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // Container height should include the 10px spacing gap
        let child1 = GetWindow(hwnd!, UINT(GW_CHILD))!
        let child2 = GetWindow(child1, UINT(GW_HWNDNEXT))!

        var containerRect = RECT()
        GetWindowRect(hwnd!, &containerRect)
        let containerH = containerRect.bottom - containerRect.top

        var r1 = RECT()
        var r2 = RECT()
        GetWindowRect(child1, &r1)
        GetWindowRect(child2, &r2)
        let h1 = r1.bottom - r1.top
        let h2 = r2.bottom - r2.top
        XCTAssertEqual(containerH, h1 + h2 + 10)
    }

    func testSafeAreaInsetContentDoesNotExpandWithoutFlag() {
        let ctx = testContext()
        // Text does not set expand flags — it should keep its natural size
        let view = Text("Small")
            .safeAreaInset(edge: .top) { Text("Top") }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // Content child is the first child (rendered first)
        let child1 = GetWindow(hwnd!, UINT(GW_CHILD))
        XCTAssertNotNil(child1)

        var r = RECT()
        GetWindowRect(child1!, &r)
        let childW = r.right - r.left
        // Text natural width should be modest, not stretched to container
        XCTAssertGreaterThan(childW, 0)
        XCTAssertLessThan(childW, 400, "Content should not stretch to parent width without expand flags")
    }

    // MARK: - Searchable

    func testSearchableCreatesSearchField() {
        let ctx = testContext()
        @SwiftOpenUI.State var query = ""
        let view = Text("Content").searchable(text: $query)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // Should have an Edit child (the search field)
        var edits: [HWND] = []
        collectEditControls(in: hwnd!, into: &edits)
        XCTAssertGreaterThanOrEqual(edits.count, 1, "Should have at least one Edit control for search")
    }

    func testSearchableWithPlacement() {
        let ctx = testContext()
        @SwiftOpenUI.State var query = ""
        // All placements render as top-of-content in Batch A
        let view = Text("Content").searchable(
            text: $query, placement: .toolbar, prompt: "Search")
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        var edits: [HWND] = []
        collectEditControls(in: hwnd!, into: &edits)
        XCTAssertGreaterThanOrEqual(edits.count, 1, "Toolbar placement should still render search field")
    }

    func testSearchableIsPresentedTrue() {
        let ctx = testContext()
        @SwiftOpenUI.State var query = ""
        @SwiftOpenUI.State var presented = true
        let view = Text("Content").searchable(
            text: $query, isPresented: $presented)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        var edits: [HWND] = []
        collectEditControls(in: hwnd!, into: &edits)
        XCTAssertGreaterThanOrEqual(edits.count, 1, "isPresented=true should show search field")
    }

    func testSearchableIsPresentedFalse() {
        let ctx = testContext()
        @SwiftOpenUI.State var query = ""
        @SwiftOpenUI.State var presented = false
        let view = Text("Content").searchable(
            text: $query, isPresented: $presented)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // With isPresented=false, no Edit control should be created
        var edits: [HWND] = []
        collectEditControls(in: hwnd!, into: &edits)
        XCTAssertEqual(edits.count, 0, "isPresented=false should hide search field")
    }

    func testSearchablePromptPreserved() {
        let ctx = testContext()
        @SwiftOpenUI.State var query = ""
        let view = Text("Content").searchable(text: $query, prompt: "Find items")
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd, "Searchable with custom prompt should render")
    }

    // MARK: - Disabled Batch A

    func testDisabledButtonIsNotEnabled() {
        let ctx = testContext()
        let view = Button("Click") {}.disabled(true)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)
        XCTAssertFalse(IsWindowEnabled(hwnd!), "Disabled button should not be enabled")
    }

    func testEnabledButtonIsEnabled() {
        let ctx = testContext()
        let view = Button("Click") {}.disabled(false)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)
        XCTAssertTrue(IsWindowEnabled(hwnd!), "Non-disabled button should be enabled")
    }

    func testDisabledTextFieldIsNotEnabled() {
        let ctx = testContext()
        @SwiftOpenUI.State var text = ""
        let view = TextField("Placeholder", text: $text).disabled(true)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // TextField renders as an Edit control — check it's disabled
        var edits: [HWND] = []
        collectEditControls(in: hwnd!, into: &edits)
        if let edit = edits.first {
            XCTAssertFalse(IsWindowEnabled(edit), "Disabled TextField should have disabled Edit control")
        }
    }

    func testDisabledToggleIsNotEnabled() {
        let ctx = testContext()
        @SwiftOpenUI.State var on = false
        let view = Toggle("Switch", isOn: $on).disabled(true)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)
        XCTAssertFalse(IsWindowEnabled(hwnd!), "Disabled toggle should not be enabled")
    }

    func testNestedDisabledCannotReEnable() {
        let ctx = testContext()
        // Parent disabled(true) must not be undone by child disabled(false)
        let view = Button("Click") {}.disabled(false).disabled(true)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)
        XCTAssertFalse(IsWindowEnabled(hwnd!),
            "Ancestor disabled(true) should not be overridden by child disabled(false)")
    }

    func testDisabledVStackDisablesChildren() {
        let ctx = testContext()
        let view = VStack {
            Button("One") {}
            Button("Two") {}
        }.disabled(true)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // All children in the tree should be disabled
        XCTAssertFalse(IsWindowEnabled(hwnd!), "Container should be disabled")
        var child = GetWindow(hwnd!, UINT(GW_CHILD))
        while let c = child {
            XCTAssertFalse(IsWindowEnabled(c), "Child should be disabled")
            child = GetWindow(c, UINT(GW_HWNDNEXT))
        }
    }

    // MARK: - Disabled Batch B (action gating)

    func testDisabledButtonIgnoresClick() {
        var clicked = false
        let ctx = testContext()
        let view = Button("Click", action: { clicked = true }).disabled(true)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // Find the flat button leaf
        let button = findFlatButton(in: hwnd!, titled: "Click") ?? hwnd!

        let lParam = LPARAM(0) // coordinates (0,0)
        SendMessageW(button, UINT(WM_LBUTTONDOWN), 0, lParam)
        SendMessageW(button, UINT(WM_LBUTTONUP), 0, lParam)
        XCTAssertFalse(clicked, "Disabled button should not fire action on click")
    }

    func testDisabledButtonIgnoresKeyboard() {
        var pressed = false
        let ctx = testContext()
        let view = Button("Press", action: { pressed = true }).disabled(true)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        let button = findFlatButton(in: hwnd!, titled: "Press") ?? hwnd!

        SendMessageW(button, UINT(WM_KEYDOWN), WPARAM(VK_SPACE), 0)
        SendMessageW(button, UINT(WM_KEYUP), WPARAM(VK_SPACE), 0)
        XCTAssertFalse(pressed, "Disabled button should not fire action on Space key")
    }

    func testDisabledButtonShortcutDoesNotFire() {
        var fired = false
        let ctx = testContext()
        // Use a distinctive shortcut to avoid registry collisions
        let view = Button("Save", action: { fired = true })
            .keyboardShortcut("j", modifiers: [.command, .shift])
            .disabled(true)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        let ks = KeyboardShortcut("j", modifiers: [.command, .shift])
        let windowID = getCurrentEnvironment().windowID
        let handled = KeyboardShortcutRegistry.shared.dispatch(ks, windowID: windowID)
        XCTAssertTrue(handled, "Shortcut should be registered even when button is disabled")
        XCTAssertFalse(fired, "Disabled button's keyboard shortcut should not fire")
    }

    func testEnabledButtonStillFiresAfterDisabledGuard() {
        // Verify enabled buttons still work after the guard changes
        var clicked = false
        let ctx = testContext()
        let view = Button("Go", action: { clicked = true }).disabled(false)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        let button = findFlatButton(in: hwnd!, titled: "Go") ?? hwnd!

        let lParam = LPARAM(0)
        SendMessageW(button, UINT(WM_LBUTTONDOWN), 0, lParam)
        SendMessageW(button, UINT(WM_LBUTTONUP), 0, lParam)
        XCTAssertTrue(clicked, "Enabled button should still fire action on click")
    }

    // MARK: - ViewThatFits Batch A

    func testViewThatFitsRendersFirstChild() {
        let ctx = testContext()
        let view = ViewThatFits {
            Text("Short")
            Text("LongerFallback")
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd, "ViewThatFits should render")

        let childCount = countDirectChildren(of: hwnd!)
        XCTAssertEqual(childCount, 1, "Should render only one selected child")

        // Verify the first child ("Short") was selected, not the fallback
        let statics = collectStaticLabels(in: hwnd!)
        let texts = statics.map { windowText(of: $0) }
        XCTAssertTrue(texts.contains("Short"),
            "First fitting child should be selected")
        XCTAssertFalse(texts.contains("LongerFallback"),
            "Fallback should not be rendered when first child fits")
    }

    func testViewThatFitsFallsBackToLast() {
        let ctx = testContext()
        // First child is wider than any screen; fallback to last
        let view = ViewThatFits {
            Text("TooWide").frame(width: 99999)
            Text("Fallback")
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd, "ViewThatFits should render fallback")

        let childCount = countDirectChildren(of: hwnd!)
        XCTAssertEqual(childCount, 1, "Should render exactly one child (fallback)")

        // Verify the fallback child was selected
        let statics = collectStaticLabels(in: hwnd!)
        let texts = statics.map { windowText(of: $0) }
        XCTAssertTrue(texts.contains("Fallback"),
            "Last child should be selected as fallback")
    }

    func testViewThatFitsEmptyChildrenReturnsNil() {
        let ctx = testContext()
        let view = ViewThatFits { }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNil(hwnd, "ViewThatFits with no children should return nil")
    }

    func testViewThatFitsSingleChild() {
        let ctx = testContext()
        let view = ViewThatFits {
            Text("Only child")
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd, "ViewThatFits with one child should render it")

        let childCount = countDirectChildren(of: hwnd!)
        XCTAssertEqual(childCount, 1, "Single child should be selected")

        let statics = collectStaticLabels(in: hwnd!)
        XCTAssertTrue(statics.map { windowText(of: $0) }.contains("Only child"),
            "The single child should be the one rendered")
    }

    // MARK: - Confirmation Dialog Batch B

    func testConfirmationDialogRendersContent() {
        let ctx = testContext()
        @SwiftOpenUI.State var presented = false
        let view = Text("Content").confirmationDialog(
            "Delete?",
            isPresented: $presented,
            titleVisibility: .visible,
            actions: [AlertButton("Delete", role: .destructive)],
            message: "This cannot be undone."
        )
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd, "Confirmation dialog with message should render content")
    }

    func testConfirmationDialogHiddenTitleRendersContent() {
        let ctx = testContext()
        @SwiftOpenUI.State var presented = false
        let view = Text("Content").confirmationDialog(
            "Title",
            isPresented: $presented,
            titleVisibility: .hidden,
            actions: [AlertButton("OK")]
        )
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd, "Confirmation dialog with hidden title should render content")
    }

    func testConfirmationDialogOldOverloadStillWorks() {
        let ctx = testContext()
        @SwiftOpenUI.State var presented = false
        let view = Text("Content").confirmationDialog(
            "Are you sure?",
            isPresented: $presented,
            actions: [AlertButton("Yes"), AlertButton("No", role: .cancel)]
        )
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd, "Old convenience overload should still render")
    }

    // MARK: - Dismissal Confirmation Dialog Batch D

    func testDismissalInterceptionSetsBinding() {
        let ctx = testContext()
        @SwiftOpenUI.State var presented = true
        @SwiftOpenUI.State var shouldPresent = false
        let view = Text("Background").sheet(isPresented: $presented) {
            Text("Sheet Content")
                .dismissalConfirmationDialog(
                    "Discard changes?",
                    shouldPresent: $shouldPresent,
                    actions: [AlertButton("Discard", role: .destructive)]
                )
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // Sheet should be presented
        let root = findRootWindow(from: hwnd!)
        let sheetHwnd = win32ActiveSheetWindow(for: root)
        XCTAssertNotNil(sheetHwnd, "Sheet should be presented")

        // Simulate user close (WM_CLOSE) — should intercept, not destroy
        if let sheet = sheetHwnd {
            SendMessageW(sheet, UINT(WM_CLOSE), 0, 0)
        }

        XCTAssertTrue(shouldPresent,
            "WM_CLOSE should set shouldPresent = true instead of closing sheet")

        // Sheet should still exist after interception
        let sheetAfter = win32ActiveSheetWindow(for: root)
        XCTAssertNotNil(sheetAfter, "Sheet should remain open after interception")
    }

    func testDismissalInterceptionWrappedContentSetsBinding() {
        let ctx = testContext()
        @SwiftOpenUI.State var presented = true
        @SwiftOpenUI.State var shouldPresent = false
        let view = Text("Background").sheet(isPresented: $presented) {
            Text("Sheet Content")
                .dismissalConfirmationDialog(
                    "Discard changes?",
                    shouldPresent: $shouldPresent,
                    actions: [AlertButton("Discard", role: .destructive)]
                )
                .padding()
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        let root = findRootWindow(from: hwnd!)
        let sheetHwnd = win32ActiveSheetWindow(for: root)
        XCTAssertNotNil(sheetHwnd, "Wrapped sheet should be presented")

        if let sheet = sheetHwnd {
            SendMessageW(sheet, UINT(WM_CLOSE), 0, 0)
        }

        XCTAssertTrue(shouldPresent,
            "Wrapped dismissal confirmation should still intercept WM_CLOSE")
        XCTAssertNotNil(win32ActiveSheetWindow(for: root),
            "Wrapped sheet should remain open after interception")
    }

    func testProgrammaticDismissStillClosesWithInterception() {
        let ctx = testContext()
        @SwiftOpenUI.State var presented = true
        @SwiftOpenUI.State var shouldPresent = false
        let view = Text("Background").sheet(isPresented: $presented) {
            Text("Sheet Content")
                .dismissalConfirmationDialog(
                    "Discard?",
                    shouldPresent: $shouldPresent,
                    actions: [AlertButton("OK")]
                )
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        let root = findRootWindow(from: hwnd!)
        let sheetHwnd = win32ActiveSheetWindow(for: root)
        XCTAssertNotNil(sheetHwnd, "Sheet should be presented")

        // Programmatic dismiss: set isPresented = false and re-render
        presented = false
        let hwnd2 = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd2)

        let sheetAfter = win32ActiveSheetWindow(for: root)
        XCTAssertNil(sheetAfter, "Programmatic dismiss should still close sheet")
    }

    func testDismissalConfirmationConfirmClosesInterceptedSheet() {
        let ctx = testContext()
        @SwiftOpenUI.State var presented = true
        @SwiftOpenUI.State var shouldPresent = false
        var confirmed = false
        let view = Text("Background").sheet(isPresented: $presented) {
            Text("Sheet Content")
                .dismissalConfirmationDialog(
                    "Discard?",
                    shouldPresent: $shouldPresent,
                    actions: [
                        AlertButton("Discard", role: .destructive) { confirmed = true },
                        AlertButton("Keep Editing", role: .cancel)
                    ]
                )
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        let root = findRootWindow(from: hwnd!)
        let sheetHwnd = win32ActiveSheetWindow(for: root)
        XCTAssertNotNil(sheetHwnd, "Sheet should be presented")

        if let sheet = sheetHwnd {
            SendMessageW(sheet, UINT(WM_CLOSE), 0, 0)
        }
        XCTAssertTrue(shouldPresent, "Intercepted close should request confirmation")

        win32ConfirmationDialogTestHook = { _, _, _, _ in Int32(IDYES) }
        defer { win32ConfirmationDialogTestHook = nil }

        if let sheet = win32ActiveSheetWindow(for: root) {
            let sheetContext = RenderContext(parent: sheet, hInstance: testHInstance)
            let dialog = Text("Sheet Content").dismissalConfirmationDialog(
                "Discard?",
                shouldPresent: $shouldPresent,
                actions: [
                    AlertButton("Discard", role: .destructive) { confirmed = true },
                    AlertButton("Keep Editing", role: .cancel)
                ]
            )
            XCTAssertNotNil(winRenderView(dialog, in: sheetContext))
        } else {
            XCTFail("Expected intercepted sheet to remain open")
        }
        pumpInvokeMessages(for: root)

        XCTAssertTrue(confirmed, "Confirm action should run before dismissal")
        XCTAssertFalse(presented, "Confirming dismissal should clear the sheet binding")
        XCTAssertNil(win32ActiveSheetWindow(for: root), "Confirming should close the intercepted sheet")
    }

    func testDismissalConfirmationCancelLeavesInterceptedSheetOpen() {
        let ctx = testContext()
        @SwiftOpenUI.State var presented = true
        @SwiftOpenUI.State var shouldPresent = false
        var cancelled = false
        let view = Text("Background").sheet(isPresented: $presented) {
            Text("Sheet Content")
                .dismissalConfirmationDialog(
                    "Discard?",
                    shouldPresent: $shouldPresent,
                    actions: [
                        AlertButton("Discard", role: .destructive),
                        AlertButton("Keep Editing", role: .cancel) { cancelled = true }
                    ]
                )
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        let root = findRootWindow(from: hwnd!)
        let sheetHwnd = win32ActiveSheetWindow(for: root)
        XCTAssertNotNil(sheetHwnd, "Sheet should be presented")

        if let sheet = sheetHwnd {
            SendMessageW(sheet, UINT(WM_CLOSE), 0, 0)
        }
        XCTAssertTrue(shouldPresent, "Intercepted close should request confirmation")

        win32ConfirmationDialogTestHook = { _, _, _, _ in Int32(IDNO) }
        defer { win32ConfirmationDialogTestHook = nil }

        if let sheet = win32ActiveSheetWindow(for: root) {
            let sheetContext = RenderContext(parent: sheet, hInstance: testHInstance)
            let dialog = Text("Sheet Content").dismissalConfirmationDialog(
                "Discard?",
                shouldPresent: $shouldPresent,
                actions: [
                    AlertButton("Discard", role: .destructive),
                    AlertButton("Keep Editing", role: .cancel) { cancelled = true }
                ]
            )
            XCTAssertNotNil(winRenderView(dialog, in: sheetContext))
        } else {
            XCTFail("Expected intercepted sheet to remain open")
        }
        pumpInvokeMessages(for: root)

        XCTAssertTrue(cancelled, "Cancel action should run for a rejected dismissal")
        XCTAssertTrue(presented, "Cancel should leave the sheet presented")
        XCTAssertNotNil(win32ActiveSheetWindow(for: root), "Cancel should leave the intercepted sheet open")
    }

    func testSheetWithoutDismissalConfigStillCloses() {
        let ctx = testContext()
        @SwiftOpenUI.State var presented = true
        let view = Text("Background").sheet(isPresented: $presented) {
            Text("Plain sheet")
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        let root = findRootWindow(from: hwnd!)
        let sheetHwnd = win32ActiveSheetWindow(for: root)
        XCTAssertNotNil(sheetHwnd, "Sheet should be presented")

        // WM_CLOSE without dismissal config should destroy normally
        if let sheet = sheetHwnd {
            SendMessageW(sheet, UINT(WM_CLOSE), 0, 0)
        }

        let sheetAfter = win32ActiveSheetWindow(for: root)
        XCTAssertNil(sheetAfter, "Sheet without dismissal config should close on WM_CLOSE")
    }

    // MARK: - Searchable Batch B (tokens)

    private struct TestSearchToken: Identifiable {
        let id: String
        let name: String
    }

    func testSearchableTokensRenderChips() {
        let ctx = testContext()
        @SwiftOpenUI.State var query = ""
        let tokens: [TestSearchToken] = [
            TestSearchToken(id: "1", name: "Swift"),
            TestSearchToken(id: "2", name: "UI")
        ]
        let view = Text("Content").searchable(
            text: $query,
            tokens: .constant(tokens)
        ) { token in
            Text(token.name)
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // Should have search field + token chip statics
        let chips = collectStaticLabels(in: hwnd!)
        let chipTexts = chips.map { windowText(of: $0) }
        XCTAssertTrue(chipTexts.contains("[Swift]"), "Should render chip for 'Swift' token")
        XCTAssertTrue(chipTexts.contains("[UI]"), "Should render chip for 'UI' token")
    }

    func testSearchableEditableTokensRenderChips() {
        let ctx = testContext()
        @SwiftOpenUI.State var query = ""
        let tokens: [TestSearchToken] = [
            TestSearchToken(id: "a", name: "Open"),
            TestSearchToken(id: "b", name: "Closed")
        ]
        let view = Text("Content").searchable(
            text: $query,
            editableTokens: .constant(tokens)
        ) { token in
            Text(token.name)
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        let chips = collectStaticLabels(in: hwnd!)
        let chipTexts = chips.map { windowText(of: $0) }
        XCTAssertTrue(chipTexts.contains("[Open]"), "Should render chip for 'Open' token")
        XCTAssertTrue(chipTexts.contains("[Closed]"), "Should render chip for 'Closed' token")
    }

    func testSearchableEmptyTokensNoChips() {
        let ctx = testContext()
        @SwiftOpenUI.State var query = ""
        let tokens: [TestSearchToken] = []
        let view = Text("Content").searchable(
            text: $query,
            tokens: .constant(tokens)
        ) { token in
            Text(token.name)
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // No chip labels should be present
        let chips = collectStaticLabels(in: hwnd!)
        let chipTexts = chips.map { windowText(of: $0) }.filter { $0.hasPrefix("[") }
        XCTAssertEqual(chipTexts.count, 0, "Empty tokens should produce no chip labels")
    }

    func testSearchableTokensPreserveOrder() {
        let ctx = testContext()
        @SwiftOpenUI.State var query = ""
        let tokens: [TestSearchToken] = [
            TestSearchToken(id: "1", name: "Alpha"),
            TestSearchToken(id: "2", name: "Beta"),
            TestSearchToken(id: "3", name: "Gamma")
        ]
        let view = Text("Content").searchable(
            text: $query,
            tokens: .constant(tokens)
        ) { token in
            Text(token.name)
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // Collect chip labels and verify order by X position
        let chips = collectStaticLabelsWithPositions(in: hwnd!)
            .filter { $0.text.hasPrefix("[") }
            .sorted { $0.x < $1.x }
        XCTAssertEqual(chips.count, 3, "All 3 token chips should render")
        XCTAssertEqual(chips[0].text, "[Alpha]")
        XCTAssertEqual(chips[1].text, "[Beta]")
        XCTAssertEqual(chips[2].text, "[Gamma]")
    }

    // MARK: - Searchable Batch C (suggestions)

    func testSearchSuggestionsRenderButtons() {
        let ctx = testContext()
        @SwiftOpenUI.State var query = ""
        let view = Text("Content")
            .searchable(text: $query)
            .searchSuggestions {
                Text("Swift")
                Text("SwiftUI")
            }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // Suggestion buttons should be present as native Button controls
        var buttons: [HWND] = []
        collectButtonControls(in: hwnd!, into: &buttons)
        let labels = buttons.map { windowText(of: $0) }
        XCTAssertTrue(labels.contains("Swift"), "Should render 'Swift' suggestion button")
        XCTAssertTrue(labels.contains("SwiftUI"), "Should render 'SwiftUI' suggestion button")
    }

    func testSearchSuggestionsPreserveOrder() {
        let ctx = testContext()
        @SwiftOpenUI.State var query = ""
        let view = Text("Content")
            .searchable(text: $query)
            .searchSuggestions {
                Text("Alpha")
                Text("Beta")
                Text("Gamma")
            }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        var buttons: [HWND] = []
        collectButtonControls(in: hwnd!, into: &buttons)
        let suggestionButtons = buttons.filter {
            let t = windowText(of: $0)
            return t == "Alpha" || t == "Beta" || t == "Gamma"
        }
        XCTAssertEqual(suggestionButtons.count, 3, "All 3 suggestions should render")

        // Verify vertical order by Y position
        let positions = suggestionButtons.map { hwnd -> (text: String, y: Int32) in
            var r = RECT()
            GetWindowRect(hwnd, &r)
            return (text: windowText(of: hwnd), y: r.top)
        }.sorted { $0.y < $1.y }
        XCTAssertEqual(positions[0].text, "Alpha")
        XCTAssertEqual(positions[1].text, "Beta")
        XCTAssertEqual(positions[2].text, "Gamma")
    }

    func testSearchSuggestionCompletionWritesBinding() {
        let ctx = testContext()
        @SwiftOpenUI.State var query = ""
        let view = Text("Content")
            .searchable(text: $query)
            .searchSuggestions {
                Text("SwiftUI").searchCompletion("import SwiftUI")
            }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // Install a test subclass on the root window so WM_COMMAND forwarding
        // through the suggestion container's searchableLayoutProc actually
        // reaches dispatchCommand — exercising the real routing path.
        let root = findRootWindow(from: hwnd!)
        SetWindowSubclass(root, testCommandDispatchProc, 99, 0)
        defer { RemoveWindowSubclass(root, testCommandDispatchProc, 99) }

        // Find the suggestion button and send WM_COMMAND to its parent
        // (the suggestion container), which has searchableLayoutProc subclassed.
        var buttons: [HWND] = []
        collectButtonControls(in: hwnd!, into: &buttons)
        let suggestionBtn = buttons.first { windowText(of: $0) == "SwiftUI" }
        XCTAssertNotNil(suggestionBtn, "Should find suggestion button")

        if let btn = suggestionBtn {
            let sugContainer = GetParent(btn)!
            let controlID = GetDlgCtrlID(btn)
            // BN_CLICKED: HIWORD = 0, LOWORD = controlID, lParam = button HWND
            let wParam = WPARAM(UInt16(controlID))
            let lParam = LPARAM(Int(bitPattern: btn))
            SendMessageW(sugContainer, UINT(WM_COMMAND), wParam, lParam)
        }

        XCTAssertEqual(query, "import SwiftUI",
            "Clicking suggestion should write completion text into search binding")
    }

    func testSearchSuggestionsEmptyNoButtons() {
        let ctx = testContext()
        @SwiftOpenUI.State var query = ""
        let view = Text("Content")
            .searchable(text: $query)
        // No .searchSuggestions call — suggestions array is empty
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        var buttons: [HWND] = []
        collectButtonControls(in: hwnd!, into: &buttons)
        XCTAssertEqual(buttons.count, 0, "No suggestion buttons without searchSuggestions")
    }

    func testSearchSuggestionsWithTokens() {
        let ctx = testContext()
        @SwiftOpenUI.State var query = ""
        let tokens: [TestSearchToken] = [
            TestSearchToken(id: "1", name: "Tag")
        ]
        let view = Text("Content")
            .searchable(text: $query, tokens: .constant(tokens)) { t in Text(t.name) }
            .searchSuggestions {
                Text("Suggestion")
            }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // Both token chip and suggestion button should be present
        let chips = collectStaticLabels(in: hwnd!)
        let chipTexts = chips.map { windowText(of: $0) }
        XCTAssertTrue(chipTexts.contains("[Tag]"), "Token chip should still render")

        var buttons: [HWND] = []
        collectButtonControls(in: hwnd!, into: &buttons)
        let suggestionLabels = buttons.map { windowText(of: $0) }
        XCTAssertTrue(suggestionLabels.contains("Suggestion"), "Suggestion button should render alongside tokens")
    }

    // MARK: - Searchable Batch D (scopes)

    func testSearchScopesRenderButtons() {
        let ctx = testContext()
        @SwiftOpenUI.State var query = ""
        @SwiftOpenUI.State var scope = "all"
        let view = Text("Content")
            .searchable(text: $query)
            .searchScopes($scope, scopes: ["all", "recent", "favorites"]) { s in
                Text(s)
            }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        var buttons: [HWND] = []
        collectButtonControls(in: hwnd!, into: &buttons)
        let labels = buttons.map { windowText(of: $0) }
        // Selected scope "all" renders as "[all]", others as plain labels
        XCTAssertTrue(labels.contains("[all]"), "Selected scope should render with brackets")
        XCTAssertTrue(labels.contains("recent"), "Unselected scope should render")
        XCTAssertTrue(labels.contains("favorites"), "Unselected scope should render")
    }

    func testSearchScopesPreserveOrder() {
        let ctx = testContext()
        @SwiftOpenUI.State var query = ""
        @SwiftOpenUI.State var scope = "A"
        let view = Text("Content")
            .searchable(text: $query)
            .searchScopes($scope, scopes: ["A", "B", "C"]) { s in Text(s) }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        var buttons: [HWND] = []
        collectButtonControls(in: hwnd!, into: &buttons)
        let scopeButtons = buttons.filter {
            let t = windowText(of: $0)
            return t == "[A]" || t == "B" || t == "C"
        }.map { hwnd -> (text: String, x: Int32) in
            var r = RECT()
            GetWindowRect(hwnd, &r)
            return (text: windowText(of: hwnd), x: r.left)
        }.sorted { $0.x < $1.x }

        XCTAssertEqual(scopeButtons.count, 3)
        XCTAssertEqual(scopeButtons[0].text, "[A]")
        XCTAssertEqual(scopeButtons[1].text, "B")
        XCTAssertEqual(scopeButtons[2].text, "C")
    }

    func testSearchScopeSelectionWritesBack() {
        let ctx = testContext()
        @SwiftOpenUI.State var query = ""
        @SwiftOpenUI.State var scope = "all"
        let view = Text("Content")
            .searchable(text: $query)
            .searchScopes($scope, scopes: ["all", "recent"]) { s in Text(s) }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // Install test dispatch proc on root
        let root = findRootWindow(from: hwnd!)
        SetWindowSubclass(root, testCommandDispatchProc, 99, 0)
        defer { RemoveWindowSubclass(root, testCommandDispatchProc, 99) }

        // Find the "recent" scope button and click it via WM_COMMAND
        var buttons: [HWND] = []
        collectButtonControls(in: hwnd!, into: &buttons)
        let recentBtn = buttons.first { windowText(of: $0) == "recent" }
        XCTAssertNotNil(recentBtn, "Should find 'recent' scope button")

        if let btn = recentBtn {
            let scopeRow = GetParent(btn)!
            let controlID = GetDlgCtrlID(btn)
            let wParam = WPARAM(UInt16(controlID))
            let lParam = LPARAM(Int(bitPattern: btn))
            SendMessageW(scopeRow, UINT(WM_COMMAND), wParam, lParam)
        }

        XCTAssertEqual(scope, "recent",
            "Clicking scope should write back to selection binding")
    }

    func testSearchScopesWithSuggestionsAndTokens() {
        let ctx = testContext()
        @SwiftOpenUI.State var query = ""
        @SwiftOpenUI.State var scope = "all"
        let tokens: [TestSearchToken] = [TestSearchToken(id: "1", name: "Tag")]
        let view = Text("Content")
            .searchable(text: $query, tokens: .constant(tokens)) { t in Text(t.name) }
            .searchScopes($scope, scopes: ["all", "recent"]) { s in Text(s) }
            .searchSuggestions { Text("Hint") }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // Token chip present
        let chips = collectStaticLabels(in: hwnd!)
        XCTAssertTrue(chips.map { windowText(of: $0) }.contains("[Tag]"), "Token chip should render")

        // Scope buttons present
        var buttons: [HWND] = []
        collectButtonControls(in: hwnd!, into: &buttons)
        let labels = buttons.map { windowText(of: $0) }
        XCTAssertTrue(labels.contains("[all]") || labels.contains("all"), "Scope should render")

        // Suggestion button present
        XCTAssertTrue(labels.contains("Hint"), "Suggestion should render alongside scopes")
    }

    // MARK: - Safe area padding

    func testSafeAreaPaddingDefaultAllEdges() {
        let ctx = testContext()
        let view = Text("Hello").safeAreaPadding()
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // Container should be larger than child by 16 on each edge (synthetic default)
        let child = GetWindow(hwnd!, UINT(GW_CHILD))
        XCTAssertNotNil(child)

        var containerRect = RECT()
        GetWindowRect(hwnd!, &containerRect)
        let cw = containerRect.right - containerRect.left
        let ch = containerRect.bottom - containerRect.top

        var childRect = RECT()
        GetWindowRect(child!, &childRect)
        let childW = childRect.right - childRect.left
        let childH = childRect.bottom - childRect.top

        // 16 leading + 16 trailing = 32 extra width
        XCTAssertEqual(cw, childW + 32, "Default safeAreaPadding should add 16px on each side")
        XCTAssertEqual(ch, childH + 32, "Default safeAreaPadding should add 16px on top and bottom")
    }

    func testSafeAreaPaddingExplicitLength() {
        let ctx = testContext()
        let view = Text("Hello").safeAreaPadding(10)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        let child = GetWindow(hwnd!, UINT(GW_CHILD))
        XCTAssertNotNil(child)

        var containerRect = RECT()
        GetWindowRect(hwnd!, &containerRect)
        var childRect = RECT()
        GetWindowRect(child!, &childRect)

        let extraW = (containerRect.right - containerRect.left) - (childRect.right - childRect.left)
        let extraH = (containerRect.bottom - containerRect.top) - (childRect.bottom - childRect.top)
        XCTAssertEqual(extraW, 20, "safeAreaPadding(10) should add 10px on leading + trailing")
        XCTAssertEqual(extraH, 20, "safeAreaPadding(10) should add 10px on top + bottom")
    }

    func testSafeAreaPaddingSelectedEdges() {
        let ctx = testContext()
        let view = Text("Hello").safeAreaPadding(.top, 8)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        let child = GetWindow(hwnd!, UINT(GW_CHILD))
        XCTAssertNotNil(child)

        var containerRect = RECT()
        GetWindowRect(hwnd!, &containerRect)
        var childRect = RECT()
        GetWindowRect(child!, &childRect)

        let extraW = (containerRect.right - containerRect.left) - (childRect.right - childRect.left)
        let extraH = (containerRect.bottom - containerRect.top) - (childRect.bottom - childRect.top)
        XCTAssertEqual(extraW, 0, "Top-only padding should not add horizontal space")
        XCTAssertEqual(extraH, 8, "Top-only padding(8) should add 8px vertically")
    }

    func testSafeAreaPaddingHorizontalEdges() {
        let ctx = testContext()
        let view = Text("Hello").safeAreaPadding(.horizontal, 12)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        let child = GetWindow(hwnd!, UINT(GW_CHILD))
        XCTAssertNotNil(child)

        var containerRect = RECT()
        GetWindowRect(hwnd!, &containerRect)
        var childRect = RECT()
        GetWindowRect(child!, &childRect)

        let extraW = (containerRect.right - containerRect.left) - (childRect.right - childRect.left)
        let extraH = (containerRect.bottom - containerRect.top) - (childRect.bottom - childRect.top)
        XCTAssertEqual(extraW, 24, "Horizontal padding(12) should add 12px leading + 12px trailing")
        XCTAssertEqual(extraH, 0, "Horizontal-only padding should not add vertical space")
    }

    func testSafeAreaPaddingNegativeLengthClamps() {
        let ctx = testContext()
        let view = Text("Hello").safeAreaPadding(-5)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        let child = GetWindow(hwnd!, UINT(GW_CHILD))
        XCTAssertNotNil(child)

        var containerRect = RECT()
        GetWindowRect(hwnd!, &containerRect)
        var childRect = RECT()
        GetWindowRect(child!, &childRect)

        let extraW = (containerRect.right - containerRect.left) - (childRect.right - childRect.left)
        let extraH = (containerRect.bottom - containerRect.top) - (childRect.bottom - childRect.top)
        XCTAssertEqual(extraW, 0, "Negative length should clamp to 0")
        XCTAssertEqual(extraH, 0, "Negative length should clamp to 0")
    }

    func testSafeAreaPaddingDescriptor() {
        let node = winDescribeView(Text("Hello").safeAreaPadding(.top, 20))
        XCTAssertEqual(node.kind, .padding)
        XCTAssertEqual(node.props, .padding(
            Win32PaddingDescriptor(top: 20, bottom: 0, leading: 0, trailing: 0)
        ))
        XCTAssertEqual(node.children.count, 1)
    }

    func testSafeAreaPaddingDescriptorDefault() {
        let node = winDescribeView(Text("Hello").safeAreaPadding())
        XCTAssertEqual(node.kind, .padding)
        XCTAssertEqual(node.props, .padding(
            Win32PaddingDescriptor(top: 16, bottom: 16, leading: 16, trailing: 16)
        ))
    }

    // MARK: - Toolbar Batch A (fallback path — outside NavigationStack)

    func testToolbarSingleItem() {
        let ctx = testContext()
        let view = Text("Content").toolbar {
            ToolbarItem(placement: .trailing) {
                Button("Action") {}
            }
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd, "Toolbar with single item should render")
    }

    func testToolbarMultipleItems() {
        let ctx = testContext()
        let view = Text("Content").toolbar {
            ToolbarItem(placement: .leading) {
                Button("Back") {}
            }
            ToolbarItem(placement: .trailing) {
                Button("Save") {}
            }
            ToolbarItem(placement: .trailing) {
                Button("Share") {}
            }
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd, "Toolbar with multiple items should render")

        // Outside NavigationStack, toolbar renders as container with items + content.
        // 3 toolbar item HWNDs + 1 content HWND = at least 4 children.
        var childCount: Int = 0
        var child = GetWindow(hwnd!, UINT(GW_CHILD))
        while let c = child {
            childCount += 1
            child = GetWindow(c, UINT(GW_HWNDNEXT))
        }
        XCTAssertGreaterThanOrEqual(childCount, 4,
            "Container should have 3 toolbar item HWNDs + content HWND")
    }

    func testToolbarLeadingTrailingPlacement() {
        let ctx = testContext()
        let view = Text("Content").toolbar {
            ToolbarItem(placement: .leading) {
                Button("Lead") {}
            }
            ToolbarItem(placement: .trailing) {
                Button("Trail") {}
            }
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // Collect toolbar-bar children (y == 0) in creation order.
        // The renderer creates HWNDs in source order, so GW_CHILD + GW_HWNDNEXT
        // walks them in source order: index 0 = leading "Lead", index 1 = trailing "Trail".
        let items = collectToolbarBarChildren(in: hwnd!)
        XCTAssertEqual(items.count, 2, "Should have 2 toolbar item HWNDs at y=0")

        // The leading item (index 0) must have a smaller X than the trailing item (index 1)
        XCTAssertLessThan(items[0].x, items[1].x,
            "Leading item should be positioned left of trailing item")
    }

    func testToolbarWithID() {
        let ctx = testContext()
        let view = Text("Content").toolbar(id: "myToolbar") {
            ToolbarItem(placement: .trailing) {
                Button("Done") {}
            }
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd, "toolbar(id:content:) should render identically to toolbar(content:)")
    }

    func testToolbarEmptyContent() {
        let ctx = testContext()
        let view = Text("Content").toolbar {}
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd, "Toolbar with no items should still render content")
    }

    func testToolbarMultipleItemsPreserveOrder() {
        let ctx = testContext()
        // Three trailing items in source order: First, Second, Third.
        // The renderer positions trailing items from the right edge via
        // trailingRendered.reversed(), so the last source item ends up
        // rightmost and the first source item ends up leftmost:
        //   - "Third"  (last in source)  → positioned first from right → rightmost
        //   - "Second" (middle)          → positioned next             → middle
        //   - "First"  (first in source) → positioned last from right  → leftmost
        let view = Text("Content").toolbar {
            ToolbarItem(placement: .trailing) {
                Button("First") {}
            }
            ToolbarItem(placement: .trailing) {
                Button("Second") {}
            }
            ToolbarItem(placement: .trailing) {
                Button("Third") {}
            }
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // Collect in creation order (= source order): index 0=First, 1=Second, 2=Third
        let items = collectToolbarBarChildren(in: hwnd!)
        XCTAssertEqual(items.count, 3, "All 3 toolbar items should render at y=0")

        // "First" (index 0) should be leftmost, "Third" (index 2) should be rightmost
        XCTAssertLessThan(items[0].x, items[1].x,
            "First (source[0]) should be left of Second (source[1])")
        XCTAssertLessThan(items[1].x, items[2].x,
            "Second (source[1]) should be left of Third (source[2])")
    }

    // MARK: - Toolbar Batch A (navigation-header path — inside NavigationStack)

    func testToolbarInNavigationStack() {
        let ctx = testContext()
        let view = NavigationStack {
            Text("Content")
                .toolbar {
                    ToolbarItem(placement: .trailing) {
                        Button("Save") {}
                    }
                }
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd, "NavigationStack with toolbar should render")

        // The toolbar items are tagged with the "SwiftUIToolbarItem" window property.
        // Walk all descendants and count tagged windows.
        let tagged = collectToolbarTaggedWindows(in: hwnd!)
        XCTAssertEqual(tagged.count, 1, "One toolbar item should be tagged in header")
    }

    func testToolbarMultipleItemsInNavigationStack() {
        let ctx = testContext()
        let view = NavigationStack {
            Text("Content")
                .toolbar {
                    ToolbarItem(placement: .leading) {
                        Button("Back") {}
                    }
                    ToolbarItem(placement: .trailing) {
                        Button("Save") {}
                    }
                    ToolbarItem(placement: .trailing) {
                        Button("Share") {}
                    }
                }
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        let tagged = collectToolbarTaggedWindows(in: hwnd!)
        XCTAssertEqual(tagged.count, 3,
            "All 3 toolbar items should be tagged in navigation header")
    }

    func testToolbarLeadingTrailingInNavigationStack() {
        let ctx = testContext()
        let view = NavigationStack {
            Text("Content")
                .toolbar {
                    ToolbarItem(placement: .leading) {
                        Button("Lead") {}
                    }
                    ToolbarItem(placement: .trailing) {
                        Button("Trail") {}
                    }
                }
        }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // Tagged windows in creation order: index 0 = leading, index 1 = trailing.
        let tagged = collectToolbarTaggedWindows(in: hwnd!)
        XCTAssertEqual(tagged.count, 2, "Both items should be tagged")

        // Verify the leading item is positioned at the renderer's leading start (68).
        // The trailing item position depends on the header container width which is
        // set after toolbar rendering in the NavigationStack layout pass, so we only
        // verify it was placed at a different position.
        let parent = GetParent(tagged[0])!
        var r0 = RECT()
        var r1 = RECT()
        GetWindowRect(tagged[0], &r0)
        GetWindowRect(tagged[1], &r1)
        var pt0 = POINT(x: r0.left, y: r0.top)
        var pt1 = POINT(x: r1.left, y: r1.top)
        ScreenToClient(parent, &pt0)
        ScreenToClient(parent, &pt1)
        XCTAssertEqual(pt0.x, 68,
            "Leading item should start at renderer's leadingX origin (68)")
        XCTAssertNotEqual(pt0.x, pt1.x,
            "Leading and trailing items should be at different X positions")
    }

    // MARK: - Toolbar Batch B (visibility and removal)

    func testToolbarHiddenVisibilitySkipsRendering() {
        let ctx = testContext()
        let view = Text("Content")
            .toolbar {
                ToolbarItem(placement: .trailing) {
                    Button("Action") {}
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // With hidden visibility, the toolbar items should not be rendered.
        // The result should be the content HWND directly, no toolbar container.
        let childCount = countDirectChildren(of: hwnd!)
        // A toolbar container would have toolbar items + content as children.
        // Without toolbar, content renders directly with no extra wrapper.
        XCTAssertEqual(childCount, 0,
            "Hidden toolbar should not create a toolbar container with children")
    }

    func testToolbarRemovingPlacementFiltersItems() {
        let ctx = testContext()
        let view = Text("Content")
            .toolbar {
                ToolbarItem(placement: .leading) {
                    Button("Lead") {}
                }
                ToolbarItem(placement: .trailing) {
                    Button("Trail") {}
                }
            }
            .toolbar(removing: .leading)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // Only the trailing item should remain.
        // Fallback toolbar renders items at y=0 in a container.
        let items = collectToolbarBarChildren(in: hwnd!)
        XCTAssertEqual(items.count, 1,
            "Only trailing item should remain after removing .leading")
    }

    func testToolbarRemovingAllPlacementsReturnsContent() {
        let ctx = testContext()
        let view = Text("Content")
            .toolbar {
                ToolbarItem(placement: .trailing) {
                    Button("Action") {}
                }
            }
            .toolbar(removing: .trailing)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        // All items removed — no toolbar container, just content
        let childCount = countDirectChildren(of: hwnd!)
        XCTAssertEqual(childCount, 0,
            "Removing all placements should return content without toolbar")
    }

    func testToolbarVisibleExplicitStillRenders() {
        let ctx = testContext()
        let view = Text("Content")
            .toolbar {
                ToolbarItem(placement: .trailing) {
                    Button("Action") {}
                }
            }
            .toolbar(.visible, for: .navigationBar)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        let items = collectToolbarBarChildren(in: hwnd!)
        XCTAssertEqual(items.count, 1, "Visible toolbar should still render items")
    }

    // MARK: - Toolbar Batch B (reverse modifier order)

    func testToolbarHiddenReverseOrder() {
        let ctx = testContext()
        // Config applied before .toolbar { ... } — ToolbarView wraps ToolbarConfigurationView
        let view = Text("Content")
            .toolbar(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .trailing) {
                    Button("Action") {}
                }
            }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        let childCount = countDirectChildren(of: hwnd!)
        XCTAssertEqual(childCount, 0,
            "Hidden toolbar in reverse order should not create toolbar container")
    }

    func testToolbarRemovingReverseOrder() {
        let ctx = testContext()
        // Config applied before .toolbar { ... }
        let view = Text("Content")
            .toolbar(removing: .leading)
            .toolbar {
                ToolbarItem(placement: .leading) {
                    Button("Lead") {}
                }
                ToolbarItem(placement: .trailing) {
                    Button("Trail") {}
                }
            }
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        let items = collectToolbarBarChildren(in: hwnd!)
        XCTAssertEqual(items.count, 1,
            "Removing .leading in reverse order should leave only trailing item")
    }

    func testToolbarMixedVisibilityAndRemovalChainUsesMergedConfiguration() {
        let ctx = testContext()
        let view = Text("Content")
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .leading) {
                    Button("Lead") {}
                }
                ToolbarItem(placement: .trailing) {
                    Button("Trail") {}
                }
            }
            .toolbar(removing: .leading)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)

        let items = collectToolbarBarChildren(in: hwnd!)
        XCTAssertEqual(items.count, 1,
            "Merged visibility/removal config should still remove .leading")
    }
    // MARK: - Animation (Win32 scoping)

    /// AnimatedView sets currentAnimation for its subtree and restores it after.
    func testAnimatedViewSetsCurrentAnimation() {
        // Before rendering, no animation should be active
        XCTAssertNil(getCurrentAnimation())

        let view = Text("hello")
            .animation(.easeIn)

        ensureTestWindow()
        let context = RenderContext(parent: testWindow, hInstance: testHInstance)
        _ = winRenderView(view, in: context)
        let after = getCurrentAnimation()

        // Animation TLS should be restored to nil after rendering
        XCTAssertNil(after, "currentAnimation should be restored after AnimatedView renders")
    }

    /// AnimatedView with nil animation clears any outer animation.
    func testAnimatedViewNilOverridesOuter() {
        // Set an outer animation
        setCurrentAnimation(.easeIn)
        defer { setCurrentAnimation(nil) }

        // Wrap content in .animation(nil)
        let view = Text("hello")
            .opacity(0.5)
            .animation(nil)

        ensureTestWindow()
        let context = RenderContext(parent: testWindow, hInstance: testHInstance)
        _ = winRenderView(view, in: context)

        // After rendering, TLS should be restored to outer value
        let restored = getCurrentAnimation()
        XCTAssertNotNil(restored, "Outer animation should be restored after .animation(nil) renders")
        XCTAssertEqual(restored?.curve, Animation.easeIn.curve)
    }

    /// withAnimation still works when no .animation() wrapper is present.
    func testWithAnimationStillWorksWithoutWrapper() {
        // Simulate withAnimation setting pending animation
        setPendingAnimation(.easeOut)

        // No .animation() wrapper — D2D surface should consume pending
        let pending = consumePendingAnimation()
        XCTAssertNotNil(pending, "consumePendingAnimation should return the animation")
        XCTAssertEqual(pending?.curve, Animation.easeOut.curve)

        // Second consume should return nil (single-consumer)
        let second = consumePendingAnimation()
        XCTAssertNil(second, "consumePendingAnimation is single-consumer")
    }

    /// currentAnimation takes priority over pendingAnimation in D2D surface.
    func testCurrentAnimationPriorityOverPending() {
        // Set both channels
        setCurrentAnimation(.spring)
        setPendingAnimation(.linear)
        defer {
            setCurrentAnimation(nil)
            _ = consumePendingAnimation()
        }

        // getCurrentAnimation should return the scoped one
        let current = getCurrentAnimation()
        XCTAssertEqual(current?.curve, Animation.spring.curve)

        // Pending should still be available (not consumed)
        let pending = getPendingAnimation()
        XCTAssertNotNil(pending)
    }

    /// Win32ViewHost captures .animation() context and restores it on rebuild.
    func testViewHostCapturesAnimationAcrossRebuild() {
        let ctx = testContext()

        // Set up animation scope as if AnimatedView.winCreateWidget ran
        setCurrentAnimation(.easeInOut)
        defer { setCurrentAnimation(nil) }

        // Verify captureAnimation stores the scoped animation
        let host = Win32ViewHost(
            context: ctx,
            buildBody: { ctx in
                winRenderView(Text("test"), in: ctx)
            },
            describeBody: {
                winDescribeView(Text("test"))
            }
        )

        host.captureEnvironment()
        host.captureAnimation()

        // Clear animation scope (simulating AnimatedView.winCreateWidget defer)
        setCurrentAnimation(nil)
        XCTAssertNil(getCurrentAnimation(), "Animation should be nil after outer scope ends")

        // Simulate what rebuild does: restore captured animation
        // We test the mechanism directly since full rebuild involves
        // complex HWND lifecycle that's orthogonal to animation scoping.
        let animBeforeRebuild = getCurrentAnimation()
        XCTAssertNil(animBeforeRebuild)

        // Trigger rebuild — the animation restore happens inside rebuild()
        // which calls buildBodyWithTracking. We verify the TLS state is
        // correct by checking it wasn't leaked after rebuild completes.
        host.rebuild()
        let afterRebuild = getCurrentAnimation()
        XCTAssertNil(afterRebuild, "Animation TLS should be restored after rebuild")
    }

    // MARK: - Dashed Stroke Smoke Tests

    func testDashedRoundedRectangleRenders() {
        let ctx = testContext()
        let view = RoundedRectangle(cornerRadius: 8)
            .stroke(Color.gray, style: StrokeStyle(lineWidth: 1, dash: [6, 5]))
            .frame(width: 200, height: 100)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd, "Dashed RoundedRectangle should render an HWND")
        // Force the D2D paint path so the dash shim is actually exercised
        XCTAssertTrue(RedrawWindow(hwnd!, nil, nil, UINT(RDW_INVALIDATE | RDW_UPDATENOW | RDW_ALLCHILDREN)), "RedrawWindow should succeed")
    }

    func testDashedRectangleWithThickStrokeRenders() {
        let ctx = testContext()
        let view = Rectangle()
            .stroke(Color.blue, style: StrokeStyle(lineWidth: 3, dash: [10, 4], dashPhase: 2))
            .frame(width: 150, height: 80)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd, "Dashed Rectangle with thick stroke should render")
        XCTAssertTrue(RedrawWindow(hwnd!, nil, nil, UINT(RDW_INVALIDATE | RDW_UPDATENOW | RDW_ALLCHILDREN)), "RedrawWindow should succeed")
    }

    func testSolidStrokeStillWorks() {
        let ctx = testContext()
        let view = Circle()
            .stroke(Color.red, lineWidth: 2)
            .frame(width: 60, height: 60)
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd, "Solid stroke Circle should still render")
        XCTAssertTrue(RedrawWindow(hwnd!, nil, nil, UINT(RDW_INVALIDATE | RDW_UPDATENOW | RDW_ALLCHILDREN)), "RedrawWindow should succeed")
    }

    // MARK: - Conditional (if/else) branch rebuild

    /// Regression for docs/issues/win32-conditional-view-rebuild.md.
    ///
    /// Mirrors Synca's ContentView: a conditional whose branch depends on a
    /// computed property of an `@Observable`, flipped by a segmented Picker's
    /// binding. Exercises the FULL runtime path — `withObservationTracking`
    /// onChange → `scheduleRebuild` → `PostMessage(WM_SWIFTUI_REBUILD)` →
    /// message pump → `host.rebuild()` → branch swap. A test subclass on the
    /// parent window mirrors the real root window's WM_SWIFTUI_REBUILD handler
    /// (Win32Backend.swift). Nothing else calls `rebuild()`, so if observation
    /// fails to fire, the branch never swaps and the test fails.
    @available(macOS 14.0, iOS 17.0, *)
    func testConditionalBranchSwapsViaObservationEndToEnd() {
        let ctx = testContext()
        let model = ConditionalBranchModel()

        func makeView() -> some View {
            Group {
                if model.requiresSecondary {
                    VStack {
                        Text("dual-source")
                        Text("dual-target")
                    }
                } else {
                    Text("single-only")
                }
            }
        }

        let host = Win32ViewHost(
            context: ctx,
            buildBody: { ctx in winRenderView(makeView(), in: ctx) },
            describeBody: { winDescribeView(makeView()) }
        )

        // Establish observation exactly like winRenderStatefulView's initial render.
        let child = host.buildBodyWithTracking(
            RenderContext(parent: host.container, hInstance: ctx.hInstance)
        )
        if let c = child { host.addChild(c) }

        let originalChild = GetWindow(host.container, UINT(GW_CHILD))
        XCTAssertEqual(collectStaticLabels(in: host.container).map { windowText(of: $0) },
                       ["single-only"],
                       "initial render should show the SingleFolderView-like branch")

        // Install the same WM_SWIFTUI_REBUILD handler the real root window uses,
        // so the coalesced PostMessage from scheduleRebuild reaches rebuild().
        SetWindowSubclass(testWindow, conditionalRebuildDispatchProc, 91, 0)
        defer { RemoveWindowSubclass(testWindow, conditionalRebuildDispatchProc, 91) }

        // Flip the observable — what the segmented Picker's binding does when
        // the user clicks "Compare"/"Sync".
        model.showSecondary = true

        // Pump the queue so the posted WM_SWIFTUI_REBUILD is dispatched.
        pumpWindowMessages(for: testWindow)

        let rebuiltChild = GetWindow(host.container, UINT(GW_CHILD))
        XCTAssertNotEqual(originalChild, rebuiltChild,
                          "branch swap must destroy the old subtree and build the new branch")
        XCTAssertEqual(collectStaticLabels(in: host.container).map { windowText(of: $0) },
                       ["dual-source", "dual-target"],
                       "after the swap only the DualFolderView-like branch's labels remain")
    }

    /// Even without observation (`fromObservation == false`), a conditional
    /// branch swap must not be mistaken for an in-place text/color mutation:
    /// the descriptor diff yields a structural `.replace`, so `rebuild()` drops
    /// to a full rebuild (new child HWND) instead of patching the old subtree.
    /// Guards `winCanApplyTextColorHostMutation` / `canReuseDescriptorNode`
    /// against ever classifying a branch flip as narrow-eligible.
    func testConditionalBranchSwapForcesFullRebuildStructurally() {
        let ctx = testContext()
        var showSecondary = false

        func makeView() -> some View {
            Group {
                if showSecondary {
                    VStack {
                        Text("dual-source")
                        Text("dual-target")
                    }
                } else {
                    Text("single-only")
                }
            }
        }

        let host = Win32ViewHost(
            context: ctx,
            buildBody: { ctx in winRenderView(makeView(), in: ctx) },
            describeBody: { winDescribeView(makeView()) }
        )

        let child = host.buildBody(RenderContext(parent: host.container, hInstance: ctx.hInstance))
        if let c = child { host.addChild(c) }
        let originalChild = GetWindow(host.container, UINT(GW_CHILD))

        showSecondary = true
        host.rebuild()  // fromObservation == false → narrow path is attempted first

        let rebuiltChild = GetWindow(host.container, UINT(GW_CHILD))
        XCTAssertNotEqual(originalChild, rebuiltChild,
                          "structural branch swap must fall back to a full rebuild, not in-place mutation")
        XCTAssertEqual(collectStaticLabels(in: host.container).map { windowText(of: $0) },
                       ["dual-source", "dual-target"])
    }
}

// MARK: - Test helpers

/// `@Observable` model mirroring Synca's AppState for the conditional-branch
/// rebuild tests: `requiresSecondary` is a computed property (as
/// `AppState.requiresSecondaryFolder` is), so reading it registers
/// `showSecondary` as an observation dependency.
@available(macOS 14.0, iOS 17.0, *)
@Observable
private final class ConditionalBranchModel {
    var showSecondary = false
    var requiresSecondary: Bool { showSecondary }
}

/// Mirrors the real root window's WM_SWIFTUI_REBUILD handling
/// (Win32Backend.swift): pull the retained host out of lParam and rebuild it.
private let conditionalRebuildDispatchProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, _, _) in
    if uMsg == WM_SWIFTUI_REBUILD {
        let ptr = UnsafeMutableRawPointer(bitPattern: Int(lParam))!
        let host = Unmanaged<Win32ViewHost>.fromOpaque(ptr).takeRetainedValue()
        host.rebuild()
        return 0
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

/// Collect direct children of a toolbar container that sit at y=0 (toolbar bar row),
/// returned in creation order (GW_CHILD + GW_HWNDNEXT). Content is at y=barH (28).
private func collectToolbarBarChildren(in container: HWND) -> [(hwnd: HWND, x: Int32)] {
    var result: [(hwnd: HWND, x: Int32)] = []
    var child = GetWindow(container, UINT(GW_CHILD))
    while let c = child {
        var r = RECT()
        GetWindowRect(c, &r)
        var pt = POINT(x: r.left, y: r.top)
        ScreenToClient(container, &pt)
        if pt.y == 0 {
            result.append((hwnd: c, x: pt.x))
        }
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return result
}

private let testToolbarItemPropName: [WCHAR] = Array("SwiftUIToolbarItem".utf16) + [0]

private func collectToolbarTaggedWindows(in parent: HWND) -> [HWND] {
    var result: [HWND] = []
    collectToolbarTaggedWindowsRecursive(in: parent, into: &result)
    return result
}

private func collectToolbarTaggedWindowsRecursive(in parent: HWND, into result: inout [HWND]) {
    var child = GetWindow(parent, UINT(GW_CHILD))
    while let c = child {
        testToolbarItemPropName.withUnsafeBufferPointer { ptr in
            if GetPropW(c, ptr.baseAddress!) != nil {
                result.append(c)
            }
        }
        collectToolbarTaggedWindowsRecursive(in: c, into: &result)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
}

private func collectEditControls(in parent: HWND, into result: inout [HWND]) {
    var child = GetWindow(parent, UINT(GW_CHILD))
    while let c = child {
        if className(of: c) == "Edit" {
            result.append(c)
        }
        collectEditControls(in: c, into: &result)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
}

private func collectStaticLabels(in parent: HWND) -> [HWND] {
    var result: [HWND] = []
    collectStaticLabelsRecursive(in: parent, into: &result)
    return result
}

private func collectStaticLabelsRecursive(in parent: HWND, into result: inout [HWND]) {
    var child = GetWindow(parent, UINT(GW_CHILD))
    while let c = child {
        if className(of: c) == "Static" {
            result.append(c)
        }
        collectStaticLabelsRecursive(in: c, into: &result)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
}

private func collectStaticLabelsWithPositions(in parent: HWND) -> [(text: String, x: Int32)] {
    let statics = collectStaticLabels(in: parent)
    return statics.map { hwnd in
        var r = RECT()
        GetWindowRect(hwnd, &r)
        return (text: windowText(of: hwnd), x: r.left)
    }
}

/// Test subclass proc that forwards WM_COMMAND to dispatchCommand,
/// simulating the real app root window's WndProc for command routing tests.
private let testCommandDispatchProc: SUBCLASSPROC = { (hwnd, uMsg, wParam, lParam, uIdSubclass, dwRefData) in
    if uMsg == UINT(WM_COMMAND) {
        _ = dispatchCommand(wParam: wParam)
        return 0
    }
    return DefSubclassProc(hwnd, uMsg, wParam, lParam)
}

private func countDirectChildren(of parent: HWND) -> Int {
    var count = 0
    var child = GetWindow(parent, UINT(GW_CHILD))
    while let c = child {
        count += 1
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return count
}

private func pumpInvokeMessages(for hwnd: HWND) {
    win32PumpInvokeMessages(for: hwnd)
}

private func pumpWindowMessages(for hwnd: HWND, timeoutMs: DWORD = 50) {
    let start = GetTickCount()
    var msg = MSG()
    repeat {
        while PeekMessageW(&msg, hwnd, 0, 0, UINT(PM_REMOVE)) {
            TranslateMessage(&msg)
            DispatchMessageW(&msg)
        }
        Sleep(1)
    } while (GetTickCount() - start) < timeoutMs
}

private func collectButtonControls(in parent: HWND, into result: inout [HWND]) {
    var child = GetWindow(parent, UINT(GW_CHILD))
    while let c = child {
        if className(of: c) == "Button" {
            result.append(c)
        }
        collectButtonControls(in: c, into: &result)
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
}

private func findFlatButton(in parent: HWND, titled title: String) -> HWND? {
    var child = GetWindow(parent, UINT(GW_CHILD))
    while let c = child {
        var refData: DWORD_PTR = 0
        if className(of: c) == "SwiftUID2DSurface",
           GetWindowSubclass(c, flatButtonProc, 48, &refData),
           refData != 0 {
            let state = Unmanaged<FlatButtonState>.fromOpaque(
                UnsafeMutableRawPointer(bitPattern: UInt(refData))!
            ).takeUnretainedValue()
            if state.title == title {
                return c
            }
        }
        if let nested = findFlatButton(in: c, titled: title) {
            return nested
        }
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return nil
}

// MARK: - Regression tests for deferred stateful children, ScrollView sizing, and DragGesture

@Observable
private final class RegressionObservableModel {
    var items: [String] = ["Initial"]
}

private struct RegressionChildWithObservableView: View {
    let model: RegressionObservableModel
    @State var isEditing = false
    let onParentStateCheck: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 4) {
            Text("Count: \(model.items.count)")
            Text(isEditing ? "Editing" : "Idle")
        }
    }
}

private struct RegressionParentWithStateView: View {
    @State var parentSelection: String = "root"
    let model: RegressionObservableModel

    var body: some View {
        VStack(spacing: 4) {
            Text("Parent: \(parentSelection)")
            RegressionChildWithObservableView(model: model)
        }
    }
}

private struct RegressionScrollChildView: View {
    let model: RegressionObservableModel

    var body: some View {
        VStack(spacing: 0) {
            Color.blue.frame(width: 200, height: 400)
            Text("Items: \(model.items.count)")
        }
    }
}

private struct RegressionParentWithScrollView: View {
    @State var active = true
    let model: RegressionObservableModel

    var body: some View {
        ScrollView {
            RegressionScrollChildView(model: model)
        }
    }
}

private struct RegressionDragCanvasView: View {
    @State var dragCount = 0

    var body: some View {
        Canvas(width: 120, height: 120) { _, _, _ in }
            .onDrag(
                minimumDistance: 0,
                onChanged: { _ in dragCount += 1 },
                onEnded: { _ in dragCount += 1 }
            )
    }
}

extension Win32RenderTests {
    func testStatefulChildObservableMutationDoesNotRebuildParent() {
        let ctx = testContext()
        let model = RegressionObservableModel()
        let root = winRenderView(RegressionParentWithStateView(model: model), in: ctx)
        XCTAssertNotNil(root)

        let childHost = findFirstViewHost(in: root!, excluding: root!)
        XCTAssertNotNil(childHost, "Expected nested Win32ViewHost for child view")
        let initialChildID = childHost.map { ObjectIdentifier($0) }

        model.items.append("Second")
        pumpWindowMessages(for: testWindow, timeoutMs: 30)

        let childHostAfter = findFirstViewHost(in: root!, excluding: root!)
        XCTAssertEqual(childHostAfter.map { ObjectIdentifier($0) }, initialChildID,
                       "Mutating child's @Observable must not rebuild the parent host and replace the child host")
    }

    func testDeferredStatefulChildInsideScrollViewPreservesContentHeight() {
        let ctx = testContext()
        let model = RegressionObservableModel()
        let root = winRenderView(RegressionParentWithScrollView(model: model), in: ctx)
        XCTAssertNotNil(root)

        let scrollHwnd = findWindowByClass(in: root!, className: "SwiftUIScrollView")
        XCTAssertNotNil(scrollHwnd, "Expected SwiftUIScrollView HWND")

        if let scrollHwnd {
            var si = SCROLLINFO()
            si.cbSize = UINT(MemoryLayout<SCROLLINFO>.size)
            si.fMask = UINT(SIF_RANGE)
            GetScrollInfo(scrollHwnd, INT(SB_VERT), &si)
            XCTAssertGreaterThan(si.nMax, 200, "ScrollView contentHeight should reflect the deferred child's 400pt height, not 0")
        }
    }

    func testDragGestureDefersRebuildDuringDrag() {
        let ctx = testContext()
        let root = winRenderView(RegressionDragCanvasView(), in: ctx)
        XCTAssertNotNil(root)

        let canvasHwnd = findWindowByClass(in: root!, className: "SwiftUID2DSurface")
        XCTAssertNotNil(canvasHwnd, "Expected Canvas HWND")
        guard let canvasHwnd else { return }

        let lParam = LPARAM((20 & 0xFFFF) | ((20 & 0xFFFF) << 16))
        _ = SendMessageW(canvasHwnd, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), lParam)
        _ = SendMessageW(canvasHwnd, UINT(WM_MOUSEMOVE), WPARAM(MK_LBUTTON), LPARAM((35 & 0xFFFF) | ((35 & 0xFFFF) << 16)))
        pumpWindowMessages(for: testWindow, timeoutMs: 30)

        XCTAssertTrue(IsWindow(canvasHwnd), "Canvas HWND must survive during drag even when onChanged mutates @State")

        _ = SendMessageW(canvasHwnd, UINT(WM_LBUTTONUP), 0, LPARAM((35 & 0xFFFF) | ((35 & 0xFFFF) << 16)))
        pumpWindowMessages(for: testWindow, timeoutMs: 30)
    }

    func testRotatedStyledFramedTextCreatesD2DSurfaceWithSwappedDimensions() {
        let ctx = testContext()
        let view = Text("Clean Code")
            .font(.caption)
            .foregroundColor(.white)
            .strikethrough(true)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .frame(width: 90, height: 28)
            .rotationEffect(.degrees(-90))

        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)
        guard let hwnd else { return }

        XCTAssertEqual(className(of: hwnd), "SwiftUID2DSurface")
        var rect = RECT()
        GetWindowRect(hwnd, &rect)
        let w = rect.right - rect.left
        let h = rect.bottom - rect.top
        XCTAssertGreaterThan(h, w * 2, "90-degree rotated 90x28 text should have height > width * 2")

        _ = SendMessageW(hwnd, UINT(WM_PAINT), 0, 0)
    }

    func testD2DSurfaceInheritsBackgroundColor() {
        let ctx = testContext()
        let view = Text("Title")
            .foregroundColor(.white)
            .frame(width: 80, height: 24)
            .rotationEffect(.degrees(-90))
            .background(Color(red: 0.22, green: 0.45, blue: 0.92))

        let root = winRenderView(view, in: ctx)
        XCTAssertNotNil(root)
        guard let root else { return }

        let surface = findWindowByClass(in: root, className: "SwiftUID2DSurface")
        XCTAssertNotNil(surface, "Expected SwiftUID2DSurface child inside background container")
        guard let surface else { return }

        let bg = inheritedBackgroundColor(for: surface)
        XCTAssertEqual(bg.r, 0.22, accuracy: 0.03)
        XCTAssertEqual(bg.g, 0.45, accuracy: 0.03)
        XCTAssertEqual(bg.b, 0.92, accuracy: 0.03)
    }

    func testCustomWindowClassesHaveArrowCursor() {
        let ctx = testContext()
        let vstack = winRenderView(VStack { Text("Hi").rotationEffect(.degrees(-90)) }, in: ctx)
        let scroll = winRenderView(ScrollView { Text("S") }, in: ctx)
        XCTAssertNotNil(vstack)
        XCTAssertNotNil(scroll)

        let expectedArrow = LoadCursorW(nil, win32_IDC_ARROW())
        XCTAssertNotNil(expectedArrow)

        if let vstack {
            let stackCursor = GetClassLongPtrW(vstack, GCLP_HCURSOR)
            XCTAssertEqual(stackCursor, ULONG_PTR(UInt(bitPattern: expectedArrow)))

            if let d2d = findWindowByClass(in: vstack, className: "SwiftUID2DSurface") {
                let d2dCursor = GetClassLongPtrW(d2d, GCLP_HCURSOR)
                XCTAssertEqual(d2dCursor, ULONG_PTR(UInt(bitPattern: expectedArrow)))
            } else {
                XCTFail("Expected SwiftUID2DSurface child")
            }
        }

        if let scroll {
            let scrollCursor = GetClassLongPtrW(scroll, GCLP_HCURSOR)
            XCTAssertEqual(scrollCursor, ULONG_PTR(UInt(bitPattern: expectedArrow)))
        }
    }

    func testDoubleTapGestureFiresOnSecondClick() {
        let ctx = testContext()
        var fired = 0
        let view = VStack {
            Text("Libro")
                .frame(width: 80, height: 24)
                .rotationEffect(.degrees(-90))
        }.onTapGesture(count: 2) {
            fired += 1
        }

        let root = winRenderView(view, in: ctx)
        XCTAssertNotNil(root)
        guard let root, let surface = findWindowByClass(in: root, className: "SwiftUID2DSurface") else {
            XCTFail("Expected SwiftUID2DSurface child")
            return
        }

        _ = SendMessageW(surface, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), 0)
        _ = SendMessageW(surface, UINT(WM_LBUTTONUP), 0, 0)
        XCTAssertEqual(fired, 0, "Single click must not trigger double-tap gesture")

        _ = SendMessageW(surface, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), 0)
        _ = SendMessageW(surface, UINT(WM_LBUTTONUP), 0, 0)
        XCTAssertEqual(fired, 1, "Second click within double-click window should trigger action")
    }

    func testContainerDoubleTapSkipsChildButton() {
        let ctx = testContext()
        var buttonClicks = 0
        var containerDoubleTaps = 0
        let view = VStack {
            Button("✓") {
                buttonClicks += 1
            }
            .buttonStyle(.plain)
            Text("Libro")
        }.onTapGesture(count: 2) {
            containerDoubleTaps += 1
        }

        let root = winRenderView(view, in: ctx)
        XCTAssertNotNil(root)
        guard let root, let btn = findFlatButton(in: root, titled: "✓") else {
            XCTFail("Expected child FlatButton")
            return
        }

        let clickPos = LPARAM((2 & 0xFFFF) | ((2 & 0xFFFF) << 16))
        _ = SendMessageW(btn, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), clickPos)
        _ = SendMessageW(btn, UINT(WM_LBUTTONUP), 0, clickPos)
        _ = SendMessageW(btn, UINT(WM_LBUTTONDOWN), WPARAM(MK_LBUTTON), clickPos)
        _ = SendMessageW(btn, UINT(WM_LBUTTONUP), 0, clickPos)

        XCTAssertEqual(buttonClicks, 2, "Child button should still receive both clicks")
        XCTAssertEqual(containerDoubleTaps, 0, "Double-clicking a child button must not trigger container double-tap")
    }

    func testD2DTruncationModeHeadMiddleTail() {
        let fmt = D2DRenderer.shared.textFormat(fontSize: 14)
        XCTAssertNotNil(fmt)
        guard let fmt else { return }

        let longText = "The Pragmatic Programmer: Your Journey to Mastery"

        let headTruncated = d2dTruncatedText(longText, mode: .head, format: fmt, maxWidth: 90, maxHeight: 24, maxLines: 1)
        XCTAssertTrue(headTruncated.hasPrefix("\u{2026}"), "Head truncation must start with ellipsis")
        XCTAssertLessThan(headTruncated.count, longText.count)
        let headSuffix = String(headTruncated.dropFirst())
        XCTAssertTrue(longText.hasSuffix(headSuffix), "Head truncation should preserve trailing suffix")

        let middleTruncated = d2dTruncatedText(longText, mode: .middle, format: fmt, maxWidth: 90, maxHeight: 24, maxLines: 1)
        XCTAssertTrue(middleTruncated.contains("\u{2026}"), "Middle truncation must contain ellipsis")
        XCTAssertLessThan(middleTruncated.count, longText.count)
        if let idx = middleTruncated.firstIndex(of: "\u{2026}") {
            let prefix = String(middleTruncated[..<idx])
            let suffix = String(middleTruncated[middleTruncated.index(after: idx)...])
            XCTAssertTrue(longText.hasPrefix(prefix), "Middle truncation should preserve leading prefix")
            XCTAssertTrue(longText.hasSuffix(suffix), "Middle truncation should preserve trailing suffix")
        }

        let multiline = "First line of text\nSecond line of text\nThird line of text\nFourth line of text"
        let tailTruncated = d2dTruncatedText(multiline, mode: .tail, format: fmt, maxWidth: 80, maxHeight: 40, maxLines: 2)
        XCTAssertTrue(tailTruncated.hasSuffix("\u{2026}"), "Multi-line tail truncation should end with ellipsis")
        XCTAssertLessThan(tailTruncated.count, multiline.count)

        for mode in [TruncationMode.head, .middle, .tail] {
            let untouched = d2dTruncatedText(longText, mode: mode, format: fmt, maxWidth: 500, maxHeight: 40, maxLines: 1)
            XCTAssertEqual(untouched, longText, "Text that fits should not be truncated")
        }

        let ctx = testContext()
        let view = Text("Long book title")
            .truncationMode(.middle)
            .frame(width: 60, height: 22)
            .rotationEffect(.degrees(-90))
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)
        if let hwnd {
            _ = SendMessageW(hwnd, UINT(WM_PAINT), 0, 0)
        }
    }

    func testD2DLineLimitMeasurementAndClamping() {
        let longText = Text("This is a relatively long text string that will wrap across several lines inside a narrow frame")

        let h1 = d2dMeasure(longText.lineLimit(1).frame(width: 70), dpiScale: 1.0).height
        let h2 = d2dMeasure(longText.lineLimit(2).frame(width: 70), dpiScale: 1.0).height
        let hUnlim = d2dMeasure(longText.lineLimit(nil).frame(width: 70), dpiScale: 1.0).height

        XCTAssertLessThan(h1, h2, "lineLimit(1) height should be smaller than lineLimit(2) inside a narrow frame")
        XCTAssertLessThan(h2, hUnlim, "lineLimit(2) height should be smaller than unlimited height inside a narrow frame")

        let explicitLines = Text("L1\nL2\nL3\nL4")
        let explicitLimited = d2dMeasure(explicitLines.lineLimit(2), dpiScale: 1.0).height
        let explicitUnlimited = d2dMeasure(explicitLines.lineLimit(nil), dpiScale: 1.0).height
        XCTAssertLessThan(explicitLimited, explicitUnlimited, "Explicit newline text with lineLimit(2) must be shorter than unlimited")

        let ctx = testContext()
        let clampedView = longText
            .lineLimit(2)
            .frame(width: 70, height: 14)
            .rotationEffect(.degrees(-90))
        let hwnd = winRenderView(clampedView, in: ctx)
        XCTAssertNotNil(hwnd)
        if let hwnd {
            _ = SendMessageW(hwnd, UINT(WM_PAINT), 0, 0)
        }
    }

    func testD2DFontWeightAndFamilyCacheDistinct() {
        let segoe = D2DRenderer.shared.textFormat(fontFamily: "Segoe UI", fontSize: 15, weight: 400)
        let consolas = D2DRenderer.shared.textFormat(fontFamily: "Consolas", fontSize: 15, weight: 400)
        XCTAssertNotNil(segoe)
        XCTAssertNotNil(consolas)
        XCTAssertNotEqual(segoe, consolas, "Different font families must produce distinct cached DWriteTextFormat handles")

        let w400 = D2DRenderer.shared.textFormat(fontFamily: "Segoe UI", fontSize: 15, weight: 400)
        let w600 = D2DRenderer.shared.textFormat(fontFamily: "Segoe UI", fontSize: 15, weight: 600)
        let w700 = D2DRenderer.shared.textFormat(fontFamily: "Segoe UI", fontSize: 15, weight: 700)
        let w900 = D2DRenderer.shared.textFormat(fontFamily: "Segoe UI", fontSize: 15, weight: 900)
        XCTAssertEqual(segoe, w400, "Repeated lookup with identical parameters should return cached handle")
        XCTAssertEqual(Set([w400, w600, w700, w900].compactMap { $0 }).count, 4,
                       "Weights 400, 600, 700, 900 must produce distinct DWriteTextFormat handles")

        let ctx = testContext()
        let view = Text("Mono")
            .font(.system(size: 13, weight: .semibold, design: .monospaced))
            .rotationEffect(.degrees(-90))
        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)
        if let hwnd {
            _ = SendMessageW(hwnd, UINT(WM_PAINT), 0, 0)
        }
    }

    func testWin32HybridRunLoopFiresFoundationTimersAndWakesOnMessage() {
        ensureTestWindow()
        var fireCount = 0
        let timer = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
            fireCount += 1
        }
        defer { timer.invalidate() }

        let deadline = Date(timeIntervalSinceNow: 1.5)
        var msg = MSG()
        while fireCount < 3 && Date() < deadline {
            while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
                TranslateMessage(&msg)
                DispatchMessageW(&msg)
            }
            win32PumpFoundationRunLoopOnce()
            if PeekMessageW(&msg, nil, 0, 0, UINT(PM_NOREMOVE)) {
                continue
            }
            let waitMs = max(1, win32ComputeRunLoopWaitMs())
            _ = win32_MsgWaitForInput(waitMs)
        }

        XCTAssertGreaterThanOrEqual(fireCount, 3, "Hybrid Win32 + Foundation RunLoop must fire scheduled Timers")

        _ = PostMessageW(testWindow, UINT(WM_NULL), 0, 0)
        let start = Date()
        _ = win32_MsgWaitForInput(500)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 0.15, "win32_MsgWaitForInput must wake immediately when a Win32 message is posted")

        while PeekMessageW(&msg, testWindow, UINT(WM_NULL), UINT(WM_NULL), UINT(PM_REMOVE)) {
        }
    }

    func testCanvasDrawingContextTranslateRotateAndDrawText() {
        let ctx = testContext()
        var painted = false
        var transformed: (Float, Float, Float, Float, Float, Float)?
        var restored: (Float, Float, Float, Float, Float, Float)?
        var expectedDpi: Float = 1.0

        let view = Canvas(width: 120, height: 180) { context, _, _ in
            let d2dCtx = Unmanaged<D2DCanvasContext>.fromOpaque(
                UnsafeMutableRawPointer(context.cr)
            ).takeUnretainedValue()
            expectedDpi = d2dCtx.m11

            context.save()
            context.translate(x: 60, y: 90)
            context.rotate(-.pi / 2.0)
            transformed = (d2dCtx.m11, d2dCtx.m12, d2dCtx.m21, d2dCtx.m22, d2dCtx.dx, d2dCtx.dy)

            context.setColor(r: 1, g: 1, b: 1, a: 1)
            context.drawText(
                "Clean Code",
                x: -60, y: -12, width: 120, height: 24,
                fontSize: 12, alignment: .center, lineLimit: 2, strikethrough: true
            )

            context.restore()
            restored = (d2dCtx.m11, d2dCtx.m12, d2dCtx.m21, d2dCtx.m22, d2dCtx.dx, d2dCtx.dy)
            painted = true
        }

        let hwnd = winRenderView(view, in: ctx)
        XCTAssertNotNil(hwnd)
        guard let hwnd else { return }

        _ = SendMessageW(hwnd, UINT(WM_PAINT), 0, 0)
        XCTAssertTrue(painted, "Canvas draw closure should execute on WM_PAINT")

        if let t = transformed {
            XCTAssertEqual(t.0, 0, accuracy: 0.01)
            XCTAssertEqual(t.1, -expectedDpi, accuracy: 0.01)
            XCTAssertEqual(t.2, expectedDpi, accuracy: 0.01)
            XCTAssertEqual(t.3, 0, accuracy: 0.01)
            XCTAssertEqual(t.4, 60 * expectedDpi, accuracy: 0.05)
            XCTAssertEqual(t.5, 90 * expectedDpi, accuracy: 0.05)
        } else {
            XCTFail("Expected transformed matrix")
        }

        if let r = restored {
            XCTAssertEqual(r.0, expectedDpi, accuracy: 0.001)
            XCTAssertEqual(r.1, 0, accuracy: 0.001)
            XCTAssertEqual(r.2, 0, accuracy: 0.001)
            XCTAssertEqual(r.3, expectedDpi, accuracy: 0.001)
            XCTAssertEqual(r.4, 0, accuracy: 0.001)
            XCTAssertEqual(r.5, 0, accuracy: 0.001)
        } else {
            XCTFail("Expected restored matrix")
        }
    }

    func testNestedChildStateSurvivesParentRebuild() throws {
        let ctx = testContext()
        SetWindowSubclass(testWindow, conditionalRebuildDispatchProc, 91, 0)
        defer { RemoveWindowSubclass(testWindow, conditionalRebuildDispatchProc, 91) }

        let model = ChildCacheRegressionModel()
        model.selectedTitle = "Initial"
        let root = winRenderView(ChildCacheConditionalParentView(model: model), in: ctx)
        let rootHwnd = try XCTUnwrap(root)

        let parentHost = try XCTUnwrap(viewHost(for: rootHwnd))
        let storageBefore = try XCTUnwrap(
            parentHost.childStateCache["0:ChildCacheEditorView"]?.first as? StateStorage<String>
        )
        XCTAssertEqual(storageBefore.value, "Initial")

        storageBefore.setValue("Edited")
        model.tick += 1
        pumpWindowMessages(for: testWindow, timeoutMs: 30)

        let storageAfter = try XCTUnwrap(
            parentHost.childStateCache["0:ChildCacheEditorView"]?.first as? StateStorage<String>
        )
        XCTAssertTrue(storageAfter !== storageBefore, "Expected parent rebuild to construct new child storage")
        XCTAssertEqual(storageAfter.value, "Edited",
                       "Mounted stateful child should keep its @State across parent rebuilds")
    }

    func testConditionalChildStateResetsWhenBranchUnmountsAndRemounts() throws {
        let ctx = testContext()
        SetWindowSubclass(testWindow, conditionalRebuildDispatchProc, 91, 0)
        defer { RemoveWindowSubclass(testWindow, conditionalRebuildDispatchProc, 91) }

        let model = ChildCacheRegressionModel()
        model.selectedTitle = "Book 1"
        let root = winRenderView(ChildCacheConditionalParentView(model: model), in: ctx)
        let rootHwnd = try XCTUnwrap(root)

        let parentHost = try XCTUnwrap(viewHost(for: rootHwnd))
        let storage1 = try XCTUnwrap(
            parentHost.childStateCache["0:ChildCacheEditorView"]?.first as? StateStorage<String>
        )
        XCTAssertEqual(storage1.value, "Book 1")
        storage1.setValue("Edited Book 1")

        // Unmount the conditional branch (simulates pressing Save / Back).
        model.selectedTitle = nil
        pumpWindowMessages(for: testWindow, timeoutMs: 30)
        XCTAssertTrue(parentHost.childStateCache.isEmpty,
                      "Unmounted conditional branch state must be pruned from childStateCache")

        // Remount the conditional branch with a second item.
        model.selectedTitle = "Book 2"
        pumpWindowMessages(for: testWindow, timeoutMs: 30)

        let storage2 = try XCTUnwrap(
            parentHost.childStateCache["0:ChildCacheEditorView"]?.first as? StateStorage<String>
        )
        XCTAssertEqual(storage2.value, "Book 2",
                       "Remounted conditional view must initialize with Book 2 instead of stale Book 1 state")
    }

    func testSheetStatefulContentDoesNotPolluteParentChildStateCache() throws {
        let ctx = testContext()
        SetWindowSubclass(testWindow, conditionalRebuildDispatchProc, 91, 0)
        defer { RemoveWindowSubclass(testWindow, conditionalRebuildDispatchProc, 91) }

        let model = ChildCacheRegressionModel()
        model.showSheet = true
        let root = winRenderView(ChildCacheSheetParentView(model: model), in: ctx)
        let rootHwnd = try XCTUnwrap(root)

        let parentHost = try XCTUnwrap(viewHost(for: rootHwnd))
        XCTAssertTrue(parentHost.childStateCache.isEmpty,
                      "Sheet content must not be cached in the presenting host's childStateCache")

        // Dismiss sheet cleanly so testWindow doesn't hold an open modal.
        model.showSheet = false
        pumpWindowMessages(for: testWindow, timeoutMs: 30)
    }

    func testWin32ZStackChildZOrderFrontToBack() throws {
        let ctx = testContext()
        let zstack = try XCTUnwrap(winRenderView(ZStack(alignment: .center) {
            Text("Back")
            Text("Front")
        }, in: ctx))

        let topmost = try XCTUnwrap(GetWindow(zstack, UINT(GW_CHILD)))
        let behind = try XCTUnwrap(GetWindow(topmost, UINT(GW_HWNDNEXT)))
        XCTAssertEqual(windowText(of: topmost), "Front")
        XCTAssertEqual(windowText(of: behind), "Back")
        XCTAssertNotEqual(GetWindowLongPtrW(topmost, GWL_STYLE) & LONG_PTR(WS_CLIPSIBLINGS), 0)
        XCTAssertNotEqual(GetWindowLongPtrW(behind, GWL_STYLE) & LONG_PTR(WS_CLIPSIBLINGS), 0)
    }

    func testWin32OverlayAndBackgroundFallbackZOrder() throws {
        let ctx = testContext()
        let overlayContainer = try XCTUnwrap(winRenderView(
            Text("Base").overlay(Text("Badge"), alignment: .topTrailing),
            in: ctx
        ))
        let topOverlay = try XCTUnwrap(GetWindow(overlayContainer, UINT(GW_CHILD)))
        let baseContent = try XCTUnwrap(GetWindow(topOverlay, UINT(GW_HWNDNEXT)))
        XCTAssertEqual(windowText(of: topOverlay), "Badge")
        XCTAssertEqual(windowText(of: baseContent), "Base")

        let bgContainer = try XCTUnwrap(winRenderView(
            Text("Foreground").background(HStack { Text("Behind") }),
            in: ctx
        ))
        let topFg = try XCTUnwrap(GetWindow(bgContainer, UINT(GW_CHILD)))
        let behindBg = try XCTUnwrap(GetWindow(topFg, UINT(GW_HWNDNEXT)))
        XCTAssertEqual(windowText(of: topFg), "Foreground")
        XCTAssertNotEqual(behindBg, topFg)
    }

    func testWin32OpacityScrimExpandsAndHandlesTap() throws {
        let ctx = testContext()
        var tapped = false
        let zstack = try XCTUnwrap(winRenderView(ZStack(alignment: .center) {
            VStack(spacing: 0) { Color.white }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: 0) { Color.black }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(0.45)
                .onTapGesture {
                    tapped = true
                }
            Text("Card")
        }, in: ctx))

        let cardHwnd = try XCTUnwrap(GetWindow(zstack, UINT(GW_CHILD)))
        let scrimHwnd = try XCTUnwrap(GetWindow(cardHwnd, UINT(GW_HWNDNEXT)))
        let backdropHwnd = try XCTUnwrap(GetWindow(scrimHwnd, UINT(GW_HWNDNEXT)))
        XCTAssertEqual(windowText(of: cardHwnd), "Card")
        XCTAssertNotEqual(backdropHwnd, scrimHwnd)
        XCTAssertTrue(shouldExpandWidth(scrimHwnd))
        XCTAssertTrue(shouldExpandHeight(scrimHwnd))

        SetWindowPos(zstack, nil, 0, 0, 300, 200, UINT(SWP_NOZORDER | SWP_NOMOVE))
        _ = SendMessageW(scrimHwnd, UINT(WM_LBUTTONDOWN), 0, 0)
        _ = SendMessageW(scrimHwnd, UINT(WM_LBUTTONUP), 0, 0)
        XCTAssertTrue(tapped)
    }

    func testWin32GeometryReaderExpandsAndUpdatesOnResize() throws {
        let ctx = testContext()
        var observedWidths: [Double] = []
        let geoHwnd = try XCTUnwrap(winRenderView(GeometryReader { proxy in
            observedWidths.append(proxy.size.width)
            return Text("W:\(Int(proxy.size.width.rounded()))")
        }, in: ctx))

        XCTAssertTrue(shouldExpandWidth(geoHwnd))
        XCTAssertTrue(shouldExpandHeight(geoHwnd))
        let countBefore = observedWidths.count

        let scale = dpiScaleFactor(for: testWindow)
        let targetW = Int32((420.0 * scale).rounded())
        let targetH = Int32((260.0 * scale).rounded())
        SetWindowPos(geoHwnd, nil, 0, 0, targetW, targetH, UINT(SWP_NOZORDER | SWP_NOMOVE))

        XCTAssertGreaterThan(observedWidths.count, countBefore)
        XCTAssertEqual(observedWidths.last ?? 0, 420.0, accuracy: 1.0)
        let child = try XCTUnwrap(GetWindow(geoHwnd, UINT(GW_CHILD)))
        XCTAssertEqual(windowText(of: child), "W:420")
    }

    func testWin32CornerRadiusUpdatesRegionOnResize() throws {
        let ctx = testContext()
        let rounded = try XCTUnwrap(winRenderView(
            VStack(spacing: 0) { Color.blue }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .cornerRadius(12),
            in: ctx
        ))

        SetWindowPos(rounded, nil, 0, 0, 280, 180, UINT(SWP_NOZORDER | SWP_NOMOVE))
        var rgnBox = RECT()
        let rgnType = GetWindowRgnBox(rounded, &rgnBox)
        XCTAssertNotEqual(rgnType, ERROR)
        XCTAssertGreaterThanOrEqual(rgnBox.right - rgnBox.left, 270)
        XCTAssertGreaterThanOrEqual(rgnBox.bottom - rgnBox.top, 170)
    }

    // MARK: - Lifecycle, Rebuild Resizing, Canvas In-Place, & RunLoop

    func testOnAppearDoesNotRefireOnHostRebuild() throws {
        var appearCount = 0
        var triggerTick: (() -> Void)?

        struct AppearRebuildView: View {
            @State private var tick = 0
            let onAppearAction: () -> Void
            let registerTrigger: (@escaping () -> Void) -> Void

            var body: some View {
                let _ = registerTrigger { tick += 1 }
                return Text("Tick: \(tick)")
                    .onAppear {
                        onAppearAction()
                    }
            }
        }

        let ctx = testContext()
        let root = try XCTUnwrap(winRenderView(
            AppearRebuildView(
                onAppearAction: { appearCount += 1 },
                registerTrigger: { triggerTick = $0 }
            ),
            in: ctx
        ))
        let host = try XCTUnwrap(viewHost(for: root))

        var msg = MSG()
        while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
            if msg.message == WM_SWIFTUI_INVOKE {
                dispatchInvoke(lParam: msg.lParam)
            } else {
                TranslateMessage(&msg)
                DispatchMessageW(&msg)
            }
        }
        XCTAssertEqual(appearCount, 1, "onAppear should fire once on initial mount")

        triggerTick?()
        host.rebuild()
        while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
            if msg.message == WM_SWIFTUI_INVOKE {
                dispatchInvoke(lParam: msg.lParam)
            } else {
                TranslateMessage(&msg)
                DispatchMessageW(&msg)
            }
        }
        XCTAssertEqual(appearCount, 1, "onAppear must not re-fire on ViewHost rebuild")
    }

    func testOnDisappearSuppressedOnRebuildAndFiresOnUnmount() throws {
        var disappearCount = 0
        var triggerChildTick: (() -> Void)?

        struct ChildAnimView: View {
            @State private var progress = 0.0
            let onDisappearAction: () -> Void
            let registerTick: (@escaping () -> Void) -> Void

            var body: some View {
                let _ = registerTick { progress += 0.25 }
                return Text("P: \(Int(progress * 100))")
                    .onDisappear {
                        onDisappearAction()
                    }
            }
        }

        struct ParentHostView: View {
            @State private var showChild = true
            let onDisappearAction: () -> Void
            let registerTick: (@escaping () -> Void) -> Void
            let registerToggle: (@escaping (Bool) -> Void) -> Void

            var body: some View {
                let _ = registerToggle { showChild = $0 }
                if showChild {
                    ChildAnimView(onDisappearAction: onDisappearAction, registerTick: registerTick)
                } else {
                    Text("Done")
                }
            }
        }

        var setShowChild: ((Bool) -> Void)?
        let ctx = testContext()
        let parentRoot = try XCTUnwrap(winRenderView(
            ParentHostView(
                onDisappearAction: { disappearCount += 1 },
                registerTick: { triggerChildTick = $0 },
                registerToggle: { setShowChild = $0 }
            ),
            in: ctx
        ))
        let parentHost = try XCTUnwrap(viewHost(for: parentRoot))
        let childHost = try XCTUnwrap(findFirstViewHost(in: parentRoot, excluding: parentRoot))

        triggerChildTick?()
        childHost.rebuild()
        triggerChildTick?()
        childHost.rebuild()
        XCTAssertEqual(disappearCount, 0, "onDisappear must not fire during child ViewHost rebuilds")

        setShowChild?(false)
        parentHost.rebuild()
        XCTAssertEqual(disappearCount, 1, "onDisappear should fire once when child is unmounted")
    }

    func testViewHostRebuildUpdatesContainerSizeAndRelayoutsZStack() throws {
        var setExpanded: ((Bool) -> Void)?

        struct ExpandingPopupView: View {
            @State private var expanded = false
            let registerToggle: (@escaping (Bool) -> Void) -> Void

            var body: some View {
                let _ = registerToggle { expanded = $0 }
                if expanded {
                    Color.blue.frame(width: 400, height: 300)
                } else {
                    Color.red.frame(width: 200, height: 150)
                }
            }
        }

        let ctx = testContext()
        let zstack = try XCTUnwrap(winRenderView(
            ZStack(alignment: .center) {
                Color.white.frame(width: 600, height: 500)
                ExpandingPopupView { setExpanded = $0 }
            },
            in: ctx
        ))

        let host = try XCTUnwrap(findFirstViewHost(in: zstack, excluding: zstack))
        let scale = dpiScaleFactor(for: testWindow)

        var r1 = RECT()
        GetWindowRect(host.container, &r1)
        XCTAssertEqual(Double(r1.right - r1.left), 200.0 * scale, accuracy: 2.0)
        XCTAssertEqual(Double(r1.bottom - r1.top), 150.0 * scale, accuracy: 2.0)

        setExpanded?(true)
        host.rebuild()

        var r2 = RECT()
        GetWindowRect(host.container, &r2)
        XCTAssertEqual(Double(r2.right - r2.left), 400.0 * scale, accuracy: 2.0,
                       "Container width should expand to new child size after rebuild")
        XCTAssertEqual(Double(r2.bottom - r2.top), 300.0 * scale, accuracy: 2.0,
                       "Container height should expand to new child size after rebuild")

        var zr = RECT()
        GetWindowRect(zstack, &zr)
        let centerX = (r2.left + r2.right) / 2
        let zCenterX = (zr.left + zr.right) / 2
        XCTAssertLessThanOrEqual(abs(centerX - zCenterX), 2,
                                 "Parent ZStack should re-center resized child container")
    }

    func testCanvasInPlaceUpdatePreservesHWND() throws {
        var triggerTick: (() -> Void)?
        var disappearCount = 0

        struct AnimatedCanvasView: View {
            @State private var progress = 0.0
            let registerTick: (@escaping () -> Void) -> Void
            let onDisappearAction: () -> Void

            var body: some View {
                let _ = registerTick { progress += 0.5 }
                return VStack(spacing: 8) {
                    Canvas(width: 200, height: 120) { ctx, w, h in
                        ctx.setColor(r: progress, g: 0.2, b: 0.8)
                        ctx.rectangle(x: 0, y: 0, width: Double(w), height: Double(h))
                        ctx.fill()
                    }
                    .onTapGesture {}
                    Text("Anim")
                }
                .padding(8)
                .background(Color.white)
                .cornerRadius(8)
                .onAppear {}
                .onDisappear {
                    onDisappearAction()
                }
            }
        }

        let ctx = testContext()
        let root = try XCTUnwrap(winRenderView(
            AnimatedCanvasView(
                registerTick: { triggerTick = $0 },
                onDisappearAction: { disappearCount += 1 }
            ),
            in: ctx
        ))
        let host = try XCTUnwrap(viewHost(for: root))

        let canvasBefore = try XCTUnwrap(findWindowByClass(in: root, className: "SwiftUID2DSurface"))
        XCTAssertEqual(hostedNodeKind(of: canvasBefore), .canvas)

        triggerTick?()
        host.rebuild()

        let canvasAfter = try XCTUnwrap(findWindowByClass(in: root, className: "SwiftUID2DSurface"))
        XCTAssertEqual(canvasBefore, canvasAfter,
                       "Canvas HWND should be updated in place rather than destroyed/recreated")
        XCTAssertEqual(disappearCount, 0)
    }

    func testWin32RunLoopPumpFiresTimerWithoutCommonModeError() {
        var fired = false
        let timer = Timer.scheduledTimer(withTimeInterval: 0.01, repeats: false) { _ in
            fired = true
        }
        defer { timer.invalidate() }

        let deadline = Date().addingTimeInterval(0.5)
        while !fired && Date() < deadline {
            win32PumpFoundationRunLoopOnce()
            let waitMs = win32ComputeRunLoopWaitMs()
            XCTAssertLessThanOrEqual(waitMs, 16)
            Thread.sleep(forTimeInterval: 0.005)
        }
        XCTAssertTrue(fired, "Scheduled Foundation Timer should fire via win32PumpFoundationRunLoopOnce")
    }

    func testCanvasInPlaceUpdateWithViewModifierPreservesHWND() throws {
        struct CaptionMod: ViewModifier {
            func body(content: Content) -> some View {
                content
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }

        var triggerTick: (() -> Void)?

        struct ModifiedCanvasView: View {
            @State private var progress = 0.0
            let registerTick: (@escaping () -> Void) -> Void

            var body: some View {
                let _ = registerTick { progress += 0.5 }
                return VStack(spacing: 8) {
                    Canvas(width: 200, height: 120) { ctx, w, h in
                        ctx.setColor(r: progress, g: 0.4, b: 0.6)
                        ctx.rectangle(x: 0, y: 0, width: Double(w), height: Double(h))
                        ctx.fill()
                    }
                    Text("Sub")
                        .modifier(CaptionMod())
                }
                .padding(8)
                .background(Color.white)
                .cornerRadius(8)
            }
        }

        let ctx = testContext()
        let root = try XCTUnwrap(winRenderView(
            ModifiedCanvasView(registerTick: { triggerTick = $0 }),
            in: ctx
        ))
        let host = try XCTUnwrap(viewHost(for: root))

        let canvasBefore = try XCTUnwrap(findWindowByClass(in: root, className: "SwiftUID2DSurface"))
        triggerTick?()
        host.rebuild()
        let canvasAfter = try XCTUnwrap(findWindowByClass(in: root, className: "SwiftUID2DSurface"))

        XCTAssertEqual(canvasBefore, canvasAfter,
                       "Canvas HWND must remain identical when sibling uses ViewModifier/AnyView")
    }

    func testVStackContainingSingleHStackPreservesHorizontalLayout() throws {
        let view = VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text("Left")
                Button("Right") {}
            }
        }

        let ctx = testContext()
        let root = try XCTUnwrap(winRenderView(view, in: ctx))

        let leftHwnd = try XCTUnwrap(findWindowByClass(in: root, className: "Static"))
        let rightHwnd = try XCTUnwrap(findWindowByClass(in: root, className: "SwiftUID2DSurface"))

        var leftRect = RECT()
        var rightRect = RECT()
        GetWindowRect(leftHwnd, &leftRect)
        GetWindowRect(rightHwnd, &rightRect)

        XCTAssertGreaterThan(rightRect.left, leftRect.left,
                             "HStack inside VStack must lay out children horizontally, not stack vertically")
    }

    func testViewHostMirrorsChildCornerRadiusRegion() throws {
        struct RoundedHostedView: View {
            @State private var flag = false
            var body: some View {
                VStack {
                    Text(flag ? "B" : "A")
                }
                .frame(width: 120, height: 80)
                .background(Color.red)
                .cornerRadius(12)
            }
        }

        let ctx = testContext()
        let root = try XCTUnwrap(winRenderView(RoundedHostedView(), in: ctx))
        guard let rgn = CreateRectRgn(0, 0, 0, 0) else {
            XCTFail("CreateRectRgn failed")
            return
        }
        defer { DeleteObject(rgn) }

        let regionType = GetWindowRgn(root, rgn)
        XCTAssertNotEqual(regionType, 0,
                          "Win32ViewHost container should mirror its child's rounded window region")
    }

    func testToggleAndDatePickerAssignGuiFont() throws {
        let ctx = testContext()
        let toggleHwnd = try XCTUnwrap(winRenderView(
            Toggle("Mostrar fechas", isOn: .constant(true)),
            in: ctx
        ))
        let toggleFont = SendMessageW(toggleHwnd, UINT(WM_GETFONT), 0, 0)
        XCTAssertNotEqual(toggleFont, 0, "Toggle should have an explicit GUI font assigned")

        let pickerHwnd = try XCTUnwrap(winRenderView(
            DatePicker("Vence", selection: .constant(Date())),
            in: ctx
        ))
        let pickerLabelHwnd = try XCTUnwrap(findWindowByClass(in: pickerHwnd, className: "Static"))
        let pickerFont = SendMessageW(pickerLabelHwnd, UINT(WM_GETFONT), 0, 0)
        XCTAssertNotEqual(pickerFont, 0, "DatePicker label Static should have an explicit GUI font assigned")
    }

    func testTranslucentScrimCompositesUnderlyingZStackContent() throws {
        let win = CreateWindowExW(
            0,
            win32_WC_STATIC(),
            nil,
            DWORD(WS_POPUP) | DWORD(WS_CLIPCHILDREN),
            -2400, -2400, 200, 120,
            nil, nil, GetModuleHandleW(nil), nil
        )!
        defer { DestroyWindow(win) }
        ShowWindow(win, SW_SHOWNA)

        let ctx = RenderContext(parent: win, hInstance: GetModuleHandleW(nil)!)
        let view = ZStack(alignment: .center) {
            HStack(spacing: 0) {
                Color.green.frame(width: 100, height: 120)
                Color.blue.frame(width: 100, height: 120)
            }
            ZStack(alignment: .center) {
                VStack(spacing: 0) {
                    Color.black
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(0.45)

                Color.white.frame(width: 40, height: 40)
            }
            .frame(width: 200, height: 120)
        }
        .frame(width: 200, height: 120)

        let root = try XCTUnwrap(winRenderView(view, in: ctx))
        SetWindowPos(root, nil, 0, 0, 200, 120, UINT(SWP_NOZORDER))

        var msg = MSG()
        let deadline = Date().addingTimeInterval(0.25)
        while Date() < deadline {
            while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
                TranslateMessage(&msg)
                DispatchMessageW(&msg)
            }
            Thread.sleep(forTimeInterval: 0.01)
        }

        RedrawWindow(win, nil, nil, UINT(RDW_INVALIDATE | RDW_UPDATENOW | RDW_ALLCHILDREN))
        let captured = try XCTUnwrap(win32CaptureSubtreeToDIB(
            below: root, relativeTo: root, width: 200, height: 120, fallbackBG: (0, 0, 0)
        ))
        defer { DeleteObject(captured.bitmap) }
        func sampleRGB(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
            let px = captured.pixels.assumingMemoryBound(to: UInt8.self)
            let off = (y * 200 + x) * 4
            return (Int(px[off + 2]), Int(px[off + 1]), Int(px[off]))
        }

        // Sample left scrim region (x=25, y=60 -> over green) vs right scrim region (x=175, y=60 -> over blue)
        let leftRGB = sampleRGB(25, 60)
        let rightRGB = sampleRGB(175, 60)
        XCTAssertNotEqual(leftRGB.g, rightRGB.g,
                          "Translucent scrim should composite underlying ZStack colors rather than painting a uniform fill")
        XCTAssertGreaterThan(leftRGB.g, leftRGB.b, "Left scrim pixel should retain green tint from underlying view")
        XCTAssertGreaterThan(rightRGB.b, rightRGB.g, "Right scrim pixel should retain blue tint from underlying view")
    }

    func testTranslucentScrimUpdatesWhenUnderlyingViewRebuildsWithoutHidingSiblings() throws {
        let win = CreateWindowExW(
            0, win32_WC_STATIC(), nil,
            DWORD(WS_POPUP) | DWORD(WS_CLIPCHILDREN),
            -2400, -2400, 200, 120,
            nil, nil, GetModuleHandleW(nil), nil
        )!
        defer { DestroyWindow(win) }
        ShowWindow(win, SW_SHOWNA)

        let model = ScrimBgModel()
        let ctx = RenderContext(parent: win, hInstance: GetModuleHandleW(nil)!)
        let view = ZStack(alignment: .center) {
            ScrimBgView(model: model)
                .frame(width: 200, height: 120)
            ZStack(alignment: .center) {
                VStack(spacing: 0) {
                    Color.black
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(0.45)

                Color.white.frame(width: 40, height: 40)
            }
            .frame(width: 200, height: 120)
        }
        .frame(width: 200, height: 120)

        let root = try XCTUnwrap(winRenderView(view, in: ctx))
        SetWindowPos(root, nil, 0, 0, 200, 120, UINT(SWP_NOZORDER))

        func pumpAndSample(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
            var msg = MSG()
            let deadline = Date().addingTimeInterval(0.15)
            while Date() < deadline {
                while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
                    if msg.message == WM_SWIFTUI_REBUILD {
                        let ptr = UnsafeMutableRawPointer(bitPattern: Int(msg.lParam))!
                        let host = Unmanaged<Win32ViewHost>.fromOpaque(ptr).takeRetainedValue()
                        host.rebuild()
                        continue
                    }
                    TranslateMessage(&msg)
                    DispatchMessageW(&msg)
                }
                Thread.sleep(forTimeInterval: 0.01)
            }
            RedrawWindow(win, nil, nil, UINT(RDW_INVALIDATE | RDW_UPDATENOW | RDW_ALLCHILDREN))
            guard let captured = win32CaptureSubtreeToDIB(
                below: root, relativeTo: root, width: 200, height: 120, fallbackBG: (0, 0, 0)
            ) else {
                XCTFail("win32CaptureSubtreeToDIB returned nil")
                return (0, 0, 0)
            }
            defer { DeleteObject(captured.bitmap) }
            let px = captured.pixels.assumingMemoryBound(to: UInt8.self)
            let off = (y * 200 + x) * 4
            return (Int(px[off + 2]), Int(px[off + 1]), Int(px[off]))
        }

        let before = pumpAndSample(25, 60)
        XCTAssertGreaterThan(before.g, before.b,
                             "Scrim should initially capture green underlying view")

        let genBefore = win32BackdropGeneration
        model.isBlue = true
        let after = pumpAndSample(25, 60)
        XCTAssertGreaterThan(win32BackdropGeneration, genBefore,
                             "Rebuilding underlying ZStack sibling should bump win32BackdropGeneration")
        XCTAssertGreaterThan(after.b, after.g,
                             "Scrim should refresh and capture blue underlying view after rebuild")
    }

    func testCanvasOverZStackCompositesUnderlyingBackdrop() throws {
        let win = CreateWindowExW(
            0, win32_WC_STATIC(), nil,
            DWORD(WS_POPUP) | DWORD(WS_CLIPCHILDREN),
            -2400, -2400, 200, 120,
            nil, nil, GetModuleHandleW(nil), nil
        )!
        defer { DestroyWindow(win) }
        ShowWindow(win, SW_SHOWNA)

        let ctx = RenderContext(parent: win, hInstance: GetModuleHandleW(nil)!)
        let view = ZStack(alignment: .center) {
            HStack(spacing: 0) {
                Color.green.frame(width: 100, height: 120)
                Color.blue.frame(width: 100, height: 120)
            }
            Canvas(width: 200, height: 120) { _, _, _ in
                // Draw nothing — underlying green/blue must show through.
            }
        }
        .frame(width: 200, height: 120)

        let root = try XCTUnwrap(winRenderView(view, in: ctx))
        SetWindowPos(root, nil, 0, 0, 200, 120, UINT(SWP_NOZORDER))
        RedrawWindow(win, nil, nil, UINT(RDW_INVALIDATE | RDW_UPDATENOW | RDW_ALLCHILDREN))

        let cap1 = try XCTUnwrap(win32CaptureSubtreeToDIB(
            below: root, relativeTo: root, width: 200, height: 120, fallbackBG: (0, 0, 0)
        ))
        defer { DeleteObject(cap1.bitmap) }
        let px1 = cap1.pixels.assumingMemoryBound(to: UInt8.self)
        let leftOff = (60 * 200 + 25) * 4
        let rightOff = (60 * 200 + 175) * 4
        XCTAssertGreaterThan(Int(px1[leftOff + 1]), Int(px1[leftOff]),
                             "Transparent Canvas over ZStack should preserve green on the left")
        XCTAssertGreaterThan(Int(px1[rightOff]), Int(px1[rightOff + 1]),
                             "Transparent Canvas over ZStack should preserve blue on the right")

        // A Canvas wrapped in an opaque .background must NOT pierce through to the ZStack sibling.
        let win2 = CreateWindowExW(
            0, win32_WC_STATIC(), nil,
            DWORD(WS_POPUP) | DWORD(WS_CLIPCHILDREN),
            -2400, -2400, 120, 80,
            nil, nil, GetModuleHandleW(nil), nil
        )!
        defer { DestroyWindow(win2) }
        ShowWindow(win2, SW_SHOWNA)

        let ctx2 = RenderContext(parent: win2, hInstance: GetModuleHandleW(nil)!)
        let opaqueView = ZStack(alignment: .center) {
            Color.blue.frame(width: 120, height: 80)
            Canvas(width: 80, height: 60) { _, _, _ in }
                .background(Color.red)
        }
        .frame(width: 120, height: 80)

        let root2 = try XCTUnwrap(winRenderView(opaqueView, in: ctx2))
        SetWindowPos(root2, nil, 0, 0, 120, 80, UINT(SWP_NOZORDER))
        RedrawWindow(win2, nil, nil, UINT(RDW_INVALIDATE | RDW_UPDATENOW | RDW_ALLCHILDREN))

        let cap2 = try XCTUnwrap(win32CaptureSubtreeToDIB(
            below: root2, relativeTo: root2, width: 120, height: 80, fallbackBG: (0, 0, 0)
        ))
        defer { DeleteObject(cap2.bitmap) }
        let px2 = cap2.pixels.assumingMemoryBound(to: UInt8.self)
        let centerOff = (40 * 120 + 60) * 4
        XCTAssertGreaterThan(Int(px2[centerOff + 2]), Int(px2[centerOff]),
                             "Canvas with opaque .background(Color.red) should clear to red, not pierce through to blue ZStack sibling")
    }

    func testShapeUsesInheritedBackgroundNotWhite() throws {
        let win = CreateWindowExW(
            0, win32_WC_STATIC(), nil,
            DWORD(WS_POPUP) | DWORD(WS_CLIPCHILDREN),
            -2400, -2400, 100, 100,
            nil, nil, GetModuleHandleW(nil), nil
        )!
        defer { DestroyWindow(win) }
        ShowWindow(win, SW_SHOWNA)

        let ctx = RenderContext(parent: win, hInstance: GetModuleHandleW(nil)!)
        let view = Circle()
            .fill(Color.blue)
            .frame(width: 100, height: 100)
            .background(Color.red)

        let root = try XCTUnwrap(winRenderView(view, in: ctx))
        SetWindowPos(root, nil, 0, 0, 100, 100, UINT(SWP_NOZORDER))
        RedrawWindow(win, nil, nil, UINT(RDW_INVALIDATE | RDW_UPDATENOW | RDW_ALLCHILDREN))

        let cap = try XCTUnwrap(win32CaptureSubtreeToDIB(
            below: root, relativeTo: root, width: 100, height: 100, fallbackBG: (0, 0, 0)
        ))
        defer { DeleteObject(cap.bitmap) }
        let px = cap.pixels.assumingMemoryBound(to: UInt8.self)
        let cornerOff = (2 * 100 + 2) * 4
        let r = Int(px[cornerOff + 2])
        let g = Int(px[cornerOff + 1])
        let b = Int(px[cornerOff])
        XCTAssertGreaterThan(r, 180, "Shape corner should inherit red background R channel")
        XCTAssertLessThan(g, 80, "Shape corner should not fall back to white COLOR_WINDOW")
        XCTAssertLessThan(b, 80, "Shape corner should not fall back to white COLOR_WINDOW")
    }

    func testDragGestureUpdatesCanvasInPlaceWithoutDestroyingHwnd() throws {
        let win = CreateWindowExW(
            0, win32_WC_STATIC(), nil,
            DWORD(WS_POPUP) | DWORD(WS_CLIPCHILDREN),
            -2400, -2400, 200, 120,
            nil, nil, GetModuleHandleW(nil), nil
        )!
        defer { DestroyWindow(win) }
        ShowWindow(win, SW_SHOWNA)

        let ctx = RenderContext(parent: win, hInstance: GetModuleHandleW(nil)!)
        let root = try XCTUnwrap(winRenderView(LiveDragCanvasTestView(), in: ctx))
        let host = try XCTUnwrap(viewHost(for: root))
        let canvasBefore = try XCTUnwrap(findWindowByClass(in: root, className: "SwiftUID2DSurface"))

        let downLP = LPARAM(Int16(10)) | (LPARAM(Int16(10)) << 16)
        let moveLP = LPARAM(Int16(60)) | (LPARAM(Int16(30)) << 16)
        SendMessageW(canvasBefore, UINT(WM_LBUTTONDOWN), 0, downLP)
        SendMessageW(canvasBefore, UINT(WM_MOUSEMOVE), 0, moveLP)
        host.rebuild()

        let canvasAfter = try XCTUnwrap(findWindowByClass(in: root, className: "SwiftUID2DSurface"))
        XCTAssertEqual(canvasBefore, canvasAfter,
                       "DragGesture Canvas update must mutate in-place during drag without destroying the HWND")

        SendMessageW(canvasBefore, UINT(WM_LBUTTONUP), 0, moveLP)
    }

    func testTextFieldStateUpdateKeepsEditHwndAlive() throws {
        let ctx = testContext()
        let root = try XCTUnwrap(winRenderView(LiveTextFieldTestView(), in: ctx))
        let host = try XCTUnwrap(viewHost(for: root))
        let editBefore = try XCTUnwrap(findWindowByClass(in: root, className: "Edit"))

        "Hola".withCString(encodedAs: UTF16.self) { ptr in
            _ = SetWindowTextW(editBefore, ptr)
        }
        let ctrlID = GetDlgCtrlID(editBefore)
        let wParam = WPARAM(UInt32(EN_CHANGE) << 16 | UInt32(ctrlID & 0xFFFF))
        SendMessageW(editBefore, UINT(WM_COMMAND), wParam, LPARAM(Int(bitPattern: editBefore)))
        host.rebuild()

        let editAfter = try XCTUnwrap(findWindowByClass(in: root, className: "Edit"))
        XCTAssertEqual(editBefore, editAfter,
                       "Editing a TextField backed by @State should update in-place without destroying the Edit HWND")
        XCTAssertEqual(windowText(of: editAfter), "Hola")
    }

    func testScrollViewPreservesScrollPositionAcrossHostRebuild() throws {
        let ctx = testContext()
        let root = try XCTUnwrap(winRenderView(ScrollPreservationTestView(), in: ctx))
        let host = try XCTUnwrap(viewHost(for: root))
        SetWindowPos(root, nil, 0, 0, 220, 120, UINT(SWP_NOZORDER))

        let scrollBefore = try XCTUnwrap(findWindowByClass(in: root, className: "SwiftUIScrollView"))
        let thumbWParam = WPARAM((UInt32(50) << 16) | UInt32(SB_THUMBTRACK))
        SendMessageW(scrollBefore, UINT(WM_VSCROLL), thumbWParam, 0)
        let savedBefore = saveScrollStates(in: root)
        XCTAssertEqual(savedBefore.first, 50)

        // Force a structural rebuild via host
        host.rebuild()
        let savedAfter = saveScrollStates(in: root)
        XCTAssertEqual(savedAfter.first, 50,
                       "ScrollView scrollY should be preserved across ViewHost rebuild")
    }

    func testCornerRadiusClippedPreservesRoundedRegionOnResize() throws {
        let ctx = testContext()
        let view = Color.red
            .frame(width: 120, height: 80)
            .cornerRadius(12)
            .clipped()

        let hwnd = try XCTUnwrap(winRenderView(view, in: ctx))
        SetWindowPos(hwnd, nil, 0, 0, 180, 100, UINT(SWP_NOZORDER | SWP_NOMOVE))

        let rgn = CreateRectRgn(0, 0, 0, 0)!
        defer { DeleteObject(rgn) }
        XCTAssertNotEqual(GetWindowRgn(hwnd, rgn), 0)
        XCTAssertFalse(PtInRegion(rgn, 0, 0),
                       "Corner (0,0) should remain clipped out after resize when .cornerRadius is combined with .clipped")
        XCTAssertTrue(PtInRegion(rgn, 90, 50),
                      "Center pixel should remain inside rounded region after resize")
    }

    func testOverlayRepositionsOnResizeAndPropagatesFilledShapeColor() throws {
        let ctx = testContext()
        let view = SwiftOpenUI.Rectangle()
            .fill(Color.green)
            .frame(width: 80, height: 120)
            .overlay(Text("Hi"), alignment: .center)

        let container = try XCTUnwrap(winRenderView(view, in: ctx))
        SetWindowPos(container, nil, 0, 0, 200, 160, UINT(SWP_NOZORDER | SWP_NOMOVE))

        let label = try XCTUnwrap(findWindowByClass(in: container, className: "Static"))
        var containerRect = RECT()
        GetClientRect(container, &containerRect)
        var labelRect = RECT()
        GetWindowRect(label, &labelRect)
        var tl = POINT(x: labelRect.left, y: labelRect.top)
        var br = POINT(x: labelRect.right, y: labelRect.bottom)
        ScreenToClient(container, &tl)
        ScreenToClient(container, &br)
        let labelCenterX = (tl.x + br.x) / 2
        let labelCenterY = (tl.y + br.y) / 2
        XCTAssertLessThanOrEqual(abs(labelCenterX - 100), 2, "Overlay child should re-center horizontally on resize")
        XCTAssertLessThanOrEqual(abs(labelCenterY - 80), 2, "Overlay child should re-center vertically on resize")

        let screenDC = GetDC(nil)!
        defer { ReleaseDC(nil, screenDC) }
        let brushResult = SendMessageW(container, UINT(WM_CTLCOLORSTATIC),
                                       WPARAM(UInt(bitPattern: screenDC)), LPARAM(Int(bitPattern: label)))
        if let brush = HBRUSH(bitPattern: Int(brushResult)) {
            var lb = LOGBRUSH()
            GetObjectW(brush, Int32(MemoryLayout<LOGBRUSH>.size), &lb)
            XCTAssertGreaterThan(Int(win32_GetGValue(lb.lbColor)), Int(win32_GetRValue(lb.lbColor)),
                                 "Overlay over FilledShape should propagate the solid fill color to WM_CTLCOLORSTATIC")
        } else {
            XCTFail("Expected Overlay container to return a valid brush for FilledShape content")
        }
    }

    func testTapGestureIgnoresDragAwayRelease() throws {
        let ctx = testContext()
        var tapCount = 0
        let view = Text("Tap")
            .frame(width: 100, height: 40)
            .onTapGesture { tapCount += 1 }

        let hwnd = try XCTUnwrap(winRenderView(view, in: ctx))
        let staticHwnd = try XCTUnwrap(findWindowByClass(in: hwnd, className: "Static"))

        let downLP = LPARAM(Int16(10)) | (LPARAM(Int16(10)) << 16)
        let dragAwayLP = LPARAM(Int16(80)) | (LPARAM(Int16(10)) << 16)
        SendMessageW(staticHwnd, UINT(WM_LBUTTONDOWN), 0, downLP)
        SendMessageW(staticHwnd, UINT(WM_LBUTTONUP), 0, dragAwayLP)
        XCTAssertEqual(tapCount, 0, "TapGesture must ignore release after dragging past drag threshold")

        SendMessageW(staticHwnd, UINT(WM_LBUTTONDOWN), 0, downLP)
        SendMessageW(staticHwnd, UINT(WM_LBUTTONUP), 0, downLP)
        XCTAssertEqual(tapCount, 1, "TapGesture should fire on in-place click release")
    }

    func testBookAppSFSymbolsAreMapped() throws {
        let ctx = testContext()
        for sf in ["book.closed", "chart.bar", "chart.bar.fill", "gearshape", "pencil", "plus.circle.fill"] {
            let hwnd = try XCTUnwrap(winRenderView(Image(systemName: sf), in: ctx))
            let text = windowText(of: hwnd)
            // Missing SF symbols render a fallback "[name]" text label or the U+E8FD help_outline glyph.
            XCTAssertFalse(text.hasPrefix("["), "SF symbol '\(sf)' should map to a Material glyph, not fallback text '\(text)'")
            XCTAssertNotEqual(text, "\u{E8FD}", "SF symbol '\(sf)' should map to a real glyph, not help_outline placeholder")
        }
    }

    func testEraseWithInheritedBackgroundSkipsZStackHollowBrush() throws {
        let ctx = testContext()
        // Outer red background -> ZStack (returns HOLLOW_BRUSH for WM_CTLCOLORSTATIC) -> inner VStack.
        // Calling WM_ERASEBKGND on the inner VStack must NOT no-op with HOLLOW_BRUSH; it must
        // walk past the ZStack and fill with the outer red brush.
        let view = ZStack {
            VStack {
                Text("Inside ZStack")
            }
            .frame(width: 80, height: 60)
        }
        .frame(width: 100, height: 80)
        .background(Color.red)

        let root = try XCTUnwrap(winRenderView(view, in: ctx))
        func findKind(_ hwnd: HWND, _ target: Win32HostedNodeKind) -> HWND? {
            if hostedNodeKind(of: hwnd) == target { return hwnd }
            var child = GetWindow(hwnd, UINT(GW_CHILD))
            while let c = child {
                if let found = findKind(c, target) { return found }
                child = GetWindow(c, UINT(GW_HWNDNEXT))
            }
            return nil
        }
        let zStack = try XCTUnwrap(findKind(root, .zStack))
        let vStack = try XCTUnwrap(findKind(zStack, .vStack))

        let screenDC = GetDC(nil)!
        defer { ReleaseDC(nil, screenDC) }
        let memDC = CreateCompatibleDC(screenDC)!
        defer { DeleteDC(memDC) }
        let bmp = CreateCompatibleBitmap(screenDC, 100, 80)!
        defer { DeleteObject(bmp) }
        let oldBmp = SelectObject(memDC, bmp)
        defer { SelectObject(memDC, oldBmp) }

        // Pre-fill with blue so a HOLLOW_BRUSH no-op would leave blue behind.
        var full = RECT(left: 0, top: 0, right: 100, bottom: 80)
        let blueBrush = CreateSolidBrush(win32_RGB(0, 0, 255))!
        FillRect(memDC, &full, blueBrush)
        DeleteObject(blueBrush)

        _ = SendMessageW(vStack, UINT(WM_ERASEBKGND), WPARAM(UInt(bitPattern: memDC)), 0)
        let px = GetPixel(memDC, 10, 10)
        XCTAssertGreaterThan(Int(win32_GetRValue(px)), 180,
                             "eraseWithInheritedBackground must skip ZStack HOLLOW_BRUSH and fill with outer red background")
        XCTAssertLessThan(Int(win32_GetBValue(px)), 80,
                          "eraseWithInheritedBackground must not leave stale blue pixels behind")
    }

    func testHStackWithFixedHeightSiblingsAndVerticalGutterDoesNotExpandHeight() throws {
        var triggerRebuild: (() -> Void)?

        struct SpreadPopupView: View {
            @State private var tick = 0
            let registerRebuild: (@escaping () -> Void) -> Void

            var body: some View {
                let _ = registerRebuild { tick += 1 }
                Group {
                    HStack(alignment: .top, spacing: 0) {
                        Color.white.frame(width: 120, height: 200)
                        VStack(spacing: 0) {
                            Color.blue.frame(width: 8, height: 20)
                            Spacer(minLength: 0)
                        }
                        .frame(width: 10)
                        .frame(maxHeight: .infinity)
                        Color.white.frame(width: 120, height: 200)
                    }
                    .padding(8)
                    .background(tick.isMultiple(of: 2) ? Color.red : Color.orange)
                    .cornerRadius(12)
                }
            }
        }

        let ctx = testContext()
        let zstack = try XCTUnwrap(winRenderView(
            ZStack(alignment: .center) {
                Color.gray.frame(width: 600, height: 500)
                SpreadPopupView { triggerRebuild = $0 }
            },
            in: ctx
        ))

        let host = try XCTUnwrap(findFirstViewHost(in: zstack, excluding: zstack))
        let scale = dpiScaleFactor(for: testWindow)

        func assertSpreadGeometry(_ context: String) {
            XCTAssertFalse(shouldExpandHeight(host.container),
                           "HStack with fixed-height siblings and a narrow vertical gutter must not expand vertically (\(context))")
            var r = RECT()
            GetWindowRect(host.container, &r)
            XCTAssertEqual(Double(r.bottom - r.top), 216.0 * scale, accuracy: 2.0,
                           "Book spread height should remain wrapped around its pages (\(context))")
            var zr = RECT()
            GetWindowRect(zstack, &zr)
            let centerY = (r.top + r.bottom) / 2
            let zCenterY = (zr.top + zr.bottom) / 2
            XCTAssertLessThanOrEqual(abs(centerY - zCenterY), 2,
                                     "Book spread should stay vertically centered in ZStack (\(context))")
        }

        assertSpreadGeometry("initial")
        triggerRebuild?()
        host.rebuild()
        assertSpreadGeometry("after rebuild")
    }

    func testViewHostMirroredRegionUpdatesWhenChildResizes() throws {
        var setExpanded: ((Bool) -> Void)?

        struct ResizingRoundedCardView: View {
            @State private var expanded = false
            let registerToggle: (@escaping (Bool) -> Void) -> Void

            var body: some View {
                let _ = registerToggle { expanded = $0 }
                Group {
                    VStack {
                        Text("Hi")
                    }
                    .frame(width: expanded ? 320 : 160, height: expanded ? 220 : 100)
                    .background(Color.red)
                    .cornerRadius(12)
                }
            }
        }

        let ctx = testContext()
        let zstack = try XCTUnwrap(winRenderView(
            ZStack(alignment: .center) {
                Color.white.frame(width: 600, height: 500)
                ResizingRoundedCardView { setExpanded = $0 }
            },
            in: ctx
        ))

        let host = try XCTUnwrap(findFirstViewHost(in: zstack, excluding: zstack))
        let scale = dpiScaleFactor(for: testWindow)

        guard let rgn1 = CreateRectRgn(0, 0, 0, 0) else {
            XCTFail("CreateRectRgn failed")
            return
        }
        defer { DeleteObject(rgn1) }
        XCTAssertNotEqual(GetWindowRgn(host.container, rgn1), 0)
        var box1 = RECT()
        _ = GetRgnBox(rgn1, &box1)
        XCTAssertEqual(Double(box1.right - box1.left), 160.0 * scale, accuracy: 3.0)
        XCTAssertEqual(Double(box1.bottom - box1.top), 100.0 * scale, accuracy: 3.0)

        setExpanded?(true)
        host.rebuild()

        guard let rgn2 = CreateRectRgn(0, 0, 0, 0) else {
            XCTFail("CreateRectRgn failed")
            return
        }
        defer { DeleteObject(rgn2) }
        XCTAssertNotEqual(GetWindowRgn(host.container, rgn2), 0)
        var box2 = RECT()
        _ = GetRgnBox(rgn2, &box2)
        XCTAssertEqual(Double(box2.right - box2.left), 320.0 * scale, accuracy: 3.0,
                       "Mirrored corner-radius region width should grow with child")
        XCTAssertEqual(Double(box2.bottom - box2.top), 220.0 * scale, accuracy: 3.0,
                       "Mirrored corner-radius region height should grow with child")
    }

    func testViewHostRebuildRepaintsParentWhenContainerShrinks() throws {
        var shrink: (() -> Void)?

        struct ShrinkingCardView: View {
            @State private var isSmall = false
            let registerShrink: (@escaping () -> Void) -> Void

            var body: some View {
                let _ = registerShrink { isSmall = true }
                if isSmall {
                    Color.blue.frame(width: 100, height: 80)
                } else {
                    Color.red.frame(width: 220, height: 180)
                }
            }
        }

        let win = CreateWindowExW(
            0,
            win32_WC_STATIC(),
            nil,
            DWORD(WS_POPUP) | DWORD(WS_CLIPCHILDREN),
            -2400, -2400, 320, 240,
            nil, nil, GetModuleHandleW(nil), nil
        )!
        defer { DestroyWindow(win) }

        let ctx = RenderContext(parent: win, hInstance: GetModuleHandleW(nil)!)
        let zstack = try XCTUnwrap(winRenderView(
            ZStack(alignment: .center) {
                Color.green.frame(width: 320, height: 240)
                ShrinkingCardView { shrink = $0 }
            },
            in: ctx
        ))
        SetWindowPos(zstack, nil, 0, 0, 320, 240, UINT(SWP_NOZORDER))
        ShowWindow(win, SW_SHOWNOACTIVATE)
        UpdateWindow(win)

        let host = try XCTUnwrap(findFirstViewHost(in: zstack, excluding: zstack))
        shrink?()
        host.rebuild()

        guard let captured = win32CaptureSubtreeToDIB(
            below: zstack,
            relativeTo: zstack,
            width: 320,
            height: 240,
            fallbackBG: (r: 1, g: 1, b: 1)
        ) else {
            XCTFail("win32CaptureSubtreeToDIB failed")
            return
        }
        defer { DeleteObject(captured.bitmap) }

        let pixels = captured.pixels.assumingMemoryBound(to: UInt8.self)
        let idx = (50 * 320 + 80) * 4 // inside old 220x180 rect, outside new 100x80 rect
        let b = Int(pixels[idx + 0])
        let g = Int(pixels[idx + 1])
        let r = Int(pixels[idx + 2])
        XCTAssertGreaterThan(g, 160, "Uncovered parent area should repaint to green after shrink")
        XCTAssertLessThan(r, 80, "Old red card pixels must not remain after shrink")
        XCTAssertLessThan(b, 80, "Uncovered pixel should not be blue")
    }

    func testShadowViewRespectsChildCornerRadius() throws {
        let win = CreateWindowExW(
            0,
            win32_WC_STATIC(),
            nil,
            DWORD(WS_POPUP) | DWORD(WS_CLIPCHILDREN),
            -2400, -2400, 120, 120,
            nil, nil, GetModuleHandleW(nil), nil
        )!
        defer { DestroyWindow(win) }
        ShowWindow(win, SW_SHOWNA)

        let ctx = RenderContext(parent: win, hInstance: GetModuleHandleW(nil)!)
        let zstack = try XCTUnwrap(winRenderView(
            ZStack(alignment: .center) {
                Color.white.frame(width: 120, height: 120)
                Color.blue.frame(width: 60, height: 60).cornerRadius(16).shadow(radius: 2, y: 1)
            },
            in: ctx
        ))
        SetWindowPos(zstack, nil, 0, 0, 120, 120, UINT(SWP_NOZORDER))
        UpdateWindow(win)

        guard let captured = win32CaptureSubtreeToDIB(
            below: zstack,
            relativeTo: zstack,
            width: 120,
            height: 120,
            fallbackBG: (r: 1, g: 1, b: 1)
        ) else {
            XCTFail("win32CaptureSubtreeToDIB failed")
            return
        }
        defer { DeleteObject(captured.bitmap) }

        let pixels = captured.pixels.assumingMemoryBound(to: UInt8.self)
        let idx = (31 * 120 + 31) * 4 // outer corner of 60x60 box, outside 16px rounded arc
        let b = Int(pixels[idx + 0])
        let g = Int(pixels[idx + 1])
        let r = Int(pixels[idx + 2])
        XCTAssertGreaterThan(r, 230, "Rounded shadow corner should remain white, not square gray (r=\(r), g=\(g), b=\(b))")
        XCTAssertGreaterThan(g, 230, "Rounded shadow corner should remain white, not square gray (r=\(r), g=\(g), b=\(b))")
        XCTAssertGreaterThan(b, 230, "Rounded shadow corner should remain white, not square gray (r=\(r), g=\(g), b=\(b))")
    }

    func testVStackAndTextOverTranslucentScrimCompositeDarkBackdrop() throws {
        let win = CreateWindowExW(
            0,
            win32_WC_STATIC(),
            nil,
            DWORD(WS_POPUP) | DWORD(WS_CLIPCHILDREN),
            -2400, -2400, 240, 140,
            nil, nil, GetModuleHandleW(nil), nil
        )!
        defer { DestroyWindow(win) }
        ShowWindow(win, SW_SHOWNA)

        let ctx = RenderContext(parent: win, hInstance: GetModuleHandleW(nil)!)
        let zstack = try XCTUnwrap(winRenderView(
            ZStack(alignment: .center) {
                Color.green.frame(width: 240, height: 140)
                ZStack(alignment: .center) {
                    VStack(spacing: 0) { Color.black }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .opacity(0.6)
                    VStack(spacing: 8) {
                        Text("Abriendo…")
                            .foregroundColor(.white)
                    }
                    .frame(width: 180, height: 40)
                }
                .frame(width: 240, height: 140)
            },
            in: ctx
        ))
        SetWindowPos(zstack, nil, 0, 0, 240, 140, UINT(SWP_NOZORDER))
        UpdateWindow(win)

        guard let captured = win32CaptureSubtreeToDIB(
            below: zstack,
            relativeTo: zstack,
            width: 240,
            height: 140,
            fallbackBG: (r: 1, g: 1, b: 1)
        ) else {
            XCTFail("win32CaptureSubtreeToDIB failed")
            return
        }
        defer { DeleteObject(captured.bitmap) }

        let pixels = captured.pixels.assumingMemoryBound(to: UInt8.self)
        let idx = (70 * 240 + 50) * 4 // inside VStack margin over dark green scrim
        let b = Int(pixels[idx + 0])
        let g = Int(pixels[idx + 1])
        let r = Int(pixels[idx + 2])
        XCTAssertLessThan(r, 60, "VStack over scrim must not paint solid white (r=\(r), g=\(g), b=\(b))")
        XCTAssertGreaterThan(g, r + 40, "VStack over scrim should show darkened green backdrop (r=\(r), g=\(g), b=\(b))")
    }

    func testTextOverTranslucentScrimNeverPaintsWhiteAfterFontAndTextUpdate() throws {
        let win = CreateWindowExW(
            0,
            win32_WC_STATIC(),
            nil,
            DWORD(WS_POPUP) | DWORD(WS_CLIPCHILDREN),
            -2400, -2400, 240, 140,
            nil, nil, GetModuleHandleW(nil), nil
        )!
        defer { DestroyWindow(win) }
        ShowWindow(win, SW_SHOWNA)

        let ctx = RenderContext(parent: win, hInstance: GetModuleHandleW(nil)!)
        let zstack = try XCTUnwrap(winRenderView(
            ZStack(alignment: .center) {
                Color.green.frame(width: 240, height: 140)
                ZStack(alignment: .center) {
                    VStack(spacing: 0) { Color.black }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .opacity(0.6)
                    VStack(spacing: 8) {
                        Text("Abriendo…")
                            .foregroundColor(.white)
                    }
                    .frame(width: 180, height: 40)
                }
                .frame(width: 240, height: 140)
            },
            in: ctx
        ))
        SetWindowPos(zstack, nil, 0, 0, 240, 140, UINT(SWP_NOZORDER))
        UpdateWindow(win)

        let label = try XCTUnwrap(findWindowByClass(in: zstack, className: "Static"))
        let font = "Segoe UI".withCString(encodedAs: UTF16.self) { ptr in
            CreateFontW(-12, 0, 0, 0, FW_REGULAR, 0, 0, 0,
                        DWORD(DEFAULT_CHARSET), DWORD(OUT_DEFAULT_PRECIS),
                        DWORD(CLIP_DEFAULT_PRECIS), DWORD(CLEARTYPE_QUALITY),
                        DWORD(DEFAULT_PITCH) | DWORD(FF_DONTCARE), ptr)
        }
        defer { if let font { DeleteObject(font) } }
        if let font {
            SendMessageW(label, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: font)), 1)
        }
        "Abriendo libro…".withCString(encodedAs: UTF16.self) { ptr in
            _ = SetWindowTextW(label, ptr)
        }
        UpdateWindow(win)

        var labelRect = RECT()
        GetClientRect(label, &labelRect)
        let lw = labelRect.right - labelRect.left
        let lh = labelRect.bottom - labelRect.top
        XCTAssertGreaterThan(lw, 2)
        XCTAssertGreaterThan(lh, 2)

        guard let captured = win32CaptureSubtreeToDIB(
            below: zstack,
            relativeTo: label,
            width: lw,
            height: lh,
            fallbackBG: (r: 1, g: 1, b: 1)
        ) else {
            XCTFail("win32CaptureSubtreeToDIB failed")
            return
        }
        defer { DeleteObject(captured.bitmap) }

        let pixels = captured.pixels.assumingMemoryBound(to: UInt8.self)
        let idx = (1 * Int(lw) + (Int(lw) - 1)) * 4 // top-right corner pixel inside Static bounds
        let b = Int(pixels[idx + 0])
        let g = Int(pixels[idx + 1])
        let r = Int(pixels[idx + 2])
        XCTAssertLessThan(r, 60, "Static text background over scrim must not flash white after WM_SETFONT/WM_SETTEXT (r=\(r), g=\(g), b=\(b))")
        XCTAssertGreaterThan(g, r + 40, "Static text background over scrim should composite darkened green (r=\(r), g=\(g), b=\(b))")
    }

    func testCompositedWindowPaintsD2DButtonShapeAndCanvas() throws {
        registerStackClassIfNeeded(hInstance: GetModuleHandleW(nil)!)
        let win = try XCTUnwrap(
            CreateWindowExW(
                DWORD(WS_EX_COMPOSITED),
                stackContainerClassName,
                nil,
                DWORD(WS_POPUP) | DWORD(WS_CLIPCHILDREN),
                -2400, -2400, 240, 180,
                nil, nil, GetModuleHandleW(nil), nil
            ),
            "CreateWindowExW(WS_EX_COMPOSITED) failed with error \(GetLastError())"
        )
        defer { DestroyWindow(win) }

        let ctx = RenderContext(parent: win, hInstance: GetModuleHandleW(nil)!)
        let root = try XCTUnwrap(winRenderView(
            VStack(spacing: 8) {
                Button("OK") {}
                    .buttonStyle(.borderedProminent)
                Rectangle()
                    .fill(Color.red)
                    .frame(width: 80, height: 24)
                Canvas(width: 60, height: 40) { c, w, h in
                    c.setColor(r: 0, g: 0, b: 1, a: 1)
                    c.rectangle(x: 0, y: 0, width: Double(w), height: Double(h))
                    c.fill()
                }
            }
            .frame(width: 240, height: 180),
            in: ctx
        ))
        SetWindowPos(root, nil, 0, 0, 240, 180, UINT(SWP_NOZORDER))
        ShowWindow(win, SW_SHOWNA)
        UpdateWindow(win)

        guard let captured = win32CaptureSubtreeToDIB(
            below: root,
            relativeTo: root,
            width: 240,
            height: 180,
            fallbackBG: (r: 1, g: 1, b: 1)
        ) else {
            XCTFail("win32CaptureSubtreeToDIB failed")
            return
        }
        defer { DeleteObject(captured.bitmap) }

        let pixels = captured.pixels.assumingMemoryBound(to: UInt8.self)
        var sawRed = false
        var sawBlue = false
        for i in stride(from: 0, to: 240 * 180 * 4, by: 4) {
            let b = Int(pixels[i + 0])
            let g = Int(pixels[i + 1])
            let r = Int(pixels[i + 2])
            if r > 200 && g < 60 && b < 60 { sawRed = true }
            if b > 200 && r < 60 && g < 60 { sawBlue = true }
            if sawRed && sawBlue { break }
        }
        XCTAssertTrue(sawRed, "Composited window must paint red Shape via renderToDC")
        XCTAssertTrue(sawBlue, "Composited window must paint blue Canvas via renderToDC")
    }
}

private struct LiveDragCanvasTestView: View {
    @State private var dragX: Double = 0

    var body: some View {
        Canvas(width: 200, height: 120) { ctx, _, _ in
            ctx.setColor(r: 1, g: 0, b: 0, a: 1)
            ctx.rectangle(x: dragX, y: 10, width: 20, height: 20)
            ctx.fill()
        }
        .onDrag(minimumDistance: 2, onChanged: { value in
            dragX = value.translation.width
        })
    }
}

private struct LiveTextFieldTestView: View {
    @State private var text: String = ""

    var body: some View {
        TextField("Nombre", text: $text)
    }
}

private struct ScrollPreservationTestView: View {
    @State private var tick: Int = 0

    var body: some View {
        ScrollView {
            VStack(spacing: 4) {
                ForEach(0..<30, id: \.self) { i in
                    Text("Fila \(i) (\(tick))")
                }
            }
        }
    }
}

@Observable
private final class ScrimBgModel {
    var isBlue = false
}

private struct ScrimBgView: View {
    let model: ScrimBgModel
    var body: some View {
        (model.isBlue ? Color.blue : Color.green)
            .frame(width: 200, height: 120)
    }
}

@Observable
private final class ChildCacheRegressionModel {
    var selectedTitle: String? = nil
    var tick: Int = 0
    var showSheet: Bool = false
}

private struct ChildCacheEditorView: View {
    @State private var text: String

    init(initialText: String) {
        _text = State(wrappedValue: initialText)
    }

    var body: some View {
        Text(text)
    }
}

private struct ChildCacheConditionalParentView: View {
    let model: ChildCacheRegressionModel

    var body: some View {
        let _ = model.tick
        if let title = model.selectedTitle {
            ChildCacheEditorView(initialText: title)
        } else {
            Text("Shelf")
        }
    }
}

private struct ChildCacheSheetParentView: View {
    let model: ChildCacheRegressionModel

    var body: some View {
        @Bindable var bindable = model
        Text("Root")
            .sheet(isPresented: $bindable.showSheet) {
                ChildCacheEditorView(initialText: "New Book")
            }
    }
}

private func viewHost(for hwnd: HWND) -> Win32ViewHost? {
    guard className(of: hwnd) == "SwiftUIContainer" else { return nil }
    let userData = win32_GetWindowLongPtrW(hwnd, GWLP_USERDATA)
    guard userData != 0 else { return nil }
    return Unmanaged<Win32ViewHost>.fromOpaque(
        UnsafeMutableRawPointer(bitPattern: Int(userData))!
    ).takeUnretainedValue()
}

private func findFirstViewHost(in parent: HWND, excluding: HWND) -> Win32ViewHost? {
    var child = GetWindow(parent, UINT(GW_CHILD))
    while let c = child {
        if c != excluding, className(of: c) == "SwiftUIContainer" {
            let userData = win32_GetWindowLongPtrW(c, GWLP_USERDATA)
            if userData != 0 {
                return Unmanaged<Win32ViewHost>.fromOpaque(
                    UnsafeMutableRawPointer(bitPattern: Int(userData))!
                ).takeUnretainedValue()
            }
        }
        if let nested = findFirstViewHost(in: c, excluding: excluding) {
            return nested
        }
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return nil
}

private func findWindowByClass(in parent: HWND, className targetClass: String) -> HWND? {
    if className(of: parent) == targetClass {
        return parent
    }
    var child = GetWindow(parent, UINT(GW_CHILD))
    while let c = child {
        if let found = findWindowByClass(in: c, className: targetClass) {
            return found
        }
        child = GetWindow(c, UINT(GW_HWNDNEXT))
    }
    return nil
}
