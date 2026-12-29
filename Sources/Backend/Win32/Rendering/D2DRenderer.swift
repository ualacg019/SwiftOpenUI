import WinSDK
import CWin32

/// Singleton manager for Direct2D and DirectWrite factories.
/// All rendering runs on the main thread (single-threaded factory).
public class D2DRenderer {
    public static let shared = D2DRenderer()

    /// Exposed for stroke style creation in Canvas DrawingContext.
    var d2dFactory: D2DFactory? { factory }
    private var factory: D2DFactory?
    private var dwriteFactory: DWriteFactory?
    private var dcRenderTarget: D2DRenderTarget?
    private var dcBrush: D2DBrush?
    private var scratchDC: HDC?
    private var scratchBmp: HBITMAP?
    private var scratchOldBmp: HGDIOBJ?
    private var scratchW: Int32 = 0
    private var scratchH: Int32 = 0
    private var scratchInUse = false

    /// Cached text formats keyed by (fontSize, bold, italic).
    private var textFormatCache: [TextFormatKey: DWriteTextFormat] = [:]

    private init() {
        var f: D2DFactory?
        let hr = d2d1_CreateFactory(&f)
        if hr >= 0 {
            factory = f
        }

        var dwf: DWriteFactory?
        let hr2 = dwrite_CreateFactory(&dwf)
        if hr2 >= 0 {
            dwriteFactory = dwf
        }
    }

    deinit {
        if let b = dcBrush {
            d2d1_SolidColorBrush_Release(b)
        }
        if let rt = dcRenderTarget {
            d2d1_DCRenderTarget_Release(rt)
        }
        if let dc = scratchDC {
            if let old = scratchOldBmp {
                SelectObject(dc, old)
            }
            if let bmp = scratchBmp {
                DeleteObject(bmp)
            }
            DeleteDC(dc)
        }
        for fmt in textFormatCache.values {
            dwrite_TextFormat_Release(fmt)
        }
        if let dwf = dwriteFactory {
            dwrite_Factory_Release(dwf)
        }
        if let f = factory {
            d2d1_Factory_Release(f)
        }
    }

    // MARK: - Render targets

    /// Create a render target bound to an HWND.
    public func createRenderTarget(for hwnd: HWND, width: UInt32, height: UInt32) -> D2DRenderTarget? {
        guard let f = factory else { return nil }
        var target: D2DRenderTarget?
        let hr = d2d1_Factory_CreateHwndRenderTarget(f, hwnd, width, height, &target)
        return hr >= 0 ? target : nil
    }

    /// Resize an existing render target.
    public func resize(_ target: D2DRenderTarget, width: UInt32, height: UInt32) {
        d2d1_HwndRenderTarget_Resize(target, width, height)
    }

    /// Release a render target.
    public func releaseRenderTarget(_ target: D2DRenderTarget) {
        d2d1_HwndRenderTarget_Release(target)
    }

    // MARK: - Brushes

    /// Create a solid color brush on a render target.
    public func createBrush(_ target: D2DRenderTarget, r: Float, g: Float, b: Float, a: Float = 1.0) -> D2DBrush? {
        var brush: D2DBrush?
        let hr = d2d1_RenderTarget_CreateSolidColorBrush(target, r, g, b, a, &brush)
        return hr >= 0 ? brush : nil
    }

    /// Release a brush.
    public func releaseBrush(_ brush: D2DBrush) {
        d2d1_SolidColorBrush_Release(brush)
    }

    /// Render Direct2D content into an arbitrary GDI HDC via a scratch 32-bit
    /// top-down DIB and ID2D1DCRenderTarget, then BitBlt to `targetDC`.
    /// Using BitBlt respects `targetDC`'s viewport origin and clip region.
    @discardableResult
    public func renderToDC(
        _ targetDC: HDC,
        width: Int32,
        height: Int32,
        preserveDestination: Bool = false,
        backdropBitmap: HBITMAP? = nil,
        draw: (D2DRenderTarget, D2DBrush) -> Void
    ) -> Bool {
        guard width > 0, height > 0, let f = factory else { return false }

        let activeScratchDC: HDC
        let localDC: HDC?
        let localBmp: HBITMAP?
        let localOldBmp: HGDIOBJ?

        if !scratchInUse {
            if scratchDC == nil || width > scratchW || height > scratchH {
                let newW = max(width, scratchW)
                let newH = max(height, scratchH)
                if let existingDC = scratchDC {
                    if let old = scratchOldBmp { SelectObject(existingDC, old) }
                    if let bmp = scratchBmp { DeleteObject(bmp) }
                    DeleteDC(existingDC)
                    scratchDC = nil
                    scratchBmp = nil
                    scratchOldBmp = nil
                    scratchW = 0
                    scratchH = 0
                }
                var bmi = BITMAPINFO()
                bmi.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
                bmi.bmiHeader.biWidth = LONG(newW)
                bmi.bmiHeader.biHeight = -LONG(newH) // top-down
                bmi.bmiHeader.biPlanes = 1
                bmi.bmiHeader.biBitCount = 32
                bmi.bmiHeader.biCompression = DWORD(BI_RGB)

                guard let newDC = CreateCompatibleDC(targetDC) else { return false }
                var ppvBits: UnsafeMutableRawPointer?
                guard let newBmp = CreateDIBSection(newDC, &bmi, UINT(DIB_RGB_COLORS), &ppvBits, nil, 0) else {
                    DeleteDC(newDC)
                    return false
                }
                scratchOldBmp = SelectObject(newDC, newBmp)
                scratchDC = newDC
                scratchBmp = newBmp
                scratchW = newW
                scratchH = newH
            }
            guard let reusableDC = scratchDC else { return false }
            activeScratchDC = reusableDC
            localDC = nil
            localBmp = nil
            localOldBmp = nil
            scratchInUse = true
        } else {
            var bmi = BITMAPINFO()
            bmi.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
            bmi.bmiHeader.biWidth = LONG(width)
            bmi.bmiHeader.biHeight = -LONG(height) // top-down
            bmi.bmiHeader.biPlanes = 1
            bmi.bmiHeader.biBitCount = 32
            bmi.bmiHeader.biCompression = DWORD(BI_RGB)

            guard let dc = CreateCompatibleDC(targetDC) else { return false }
            var ppvBits: UnsafeMutableRawPointer?
            guard let bmp = CreateDIBSection(dc, &bmi, UINT(DIB_RGB_COLORS), &ppvBits, nil, 0) else {
                DeleteDC(dc)
                return false
            }
            localOldBmp = SelectObject(dc, bmp)
            localDC = dc
            localBmp = bmp
            activeScratchDC = dc
        }

        defer {
            if let dc = localDC {
                if let old = localOldBmp { SelectObject(dc, old) }
                if let bmp = localBmp { DeleteObject(bmp) }
                DeleteDC(dc)
            } else {
                scratchInUse = false
            }
        }

        if let backdropBitmap, let bgDC = CreateCompatibleDC(targetDC) {
            let oldBg = SelectObject(bgDC, backdropBitmap)
            BitBlt(activeScratchDC, 0, 0, width, height, bgDC, 0, 0, DWORD(SRCCOPY))
            SelectObject(bgDC, oldBg)
            DeleteDC(bgDC)
        } else if preserveDestination {
            BitBlt(activeScratchDC, 0, 0, width, height, targetDC, 0, 0, DWORD(SRCCOPY))
        }

        if dcRenderTarget == nil {
            var rt: D2DRenderTarget?
            if d2d1_Factory_CreateDCRenderTarget(f, &rt) >= 0, let rt {
                dcRenderTarget = rt
                dcBrush = createBrush(rt, r: 0, g: 0, b: 0)
            }
        }
        guard let rt = dcRenderTarget, let brush = dcBrush else { return false }

        var subRect = RECT(left: 0, top: 0, right: width, bottom: height)
        guard d2d1_DCRenderTarget_BindDC(rt, activeScratchDC, &subRect) >= 0 else {
            releaseBrush(brush)
            d2d1_DCRenderTarget_Release(rt)
            dcBrush = nil
            dcRenderTarget = nil
            return false
        }

        d2d1_RenderTarget_BeginDraw(rt)
        draw(rt, brush)
        let hr = d2d1_RenderTarget_EndDraw(rt)
        if hr < 0 {
            releaseBrush(brush)
            d2d1_DCRenderTarget_Release(rt)
            dcBrush = nil
            dcRenderTarget = nil
            return false
        }

        BitBlt(targetDC, 0, 0, width, height, activeScratchDC, 0, 0, DWORD(SRCCOPY))
        return true
    }

    // MARK: - Bitmaps

    public func createBitmapFromBGRA(
        _ target: D2DRenderTarget,
        width: UInt32,
        height: UInt32,
        pixels: UnsafePointer<UInt8>,
        pitch: UInt32
    ) -> D2DBitmap? {
        var bmp: D2DBitmap?
        let hr = d2d1_RenderTarget_CreateBitmapFromBGRA(target, width, height, pixels, pitch, &bmp)
        return hr >= 0 ? bmp : nil
    }

    public func drawBitmap(
        _ target: D2DRenderTarget,
        bitmap: D2DBitmap,
        x: Float, y: Float, width: Float, height: Float,
        opacity: Float = 1.0
    ) {
        d2d1_RenderTarget_DrawBitmap(target, bitmap, x, y, width, height, opacity)
    }

    public func releaseBitmap(_ bitmap: D2DBitmap) {
        d2d1_Bitmap_Release(bitmap)
    }

    // MARK: - Text

    /// Default-size text format scaled to the window's DPI (the D2D target is pinned to 96 DPI).
    public func textFormat(for hwnd: HWND, bold: Bool = false) -> DWriteTextFormat? {
        textFormat(fontSize: Float(defaultBodyFontSize * dpiScaleFactor(for: hwnd)), bold: bold)
    }

    /// Get or create a cached text format for the given parameters.
    public func textFormat(
        fontFamily: String = "Segoe UI",
        fontSize: Float = 14,
        bold: Bool = false,
        italic: Bool = false
    ) -> DWriteTextFormat? {
        textFormat(
            fontFamily: fontFamily,
            fontSize: fontSize,
            weight: bold ? 700 : 400,
            italic: italic
        )
    }

    /// Get or create a cached text format for the given family, size, numeric weight, and italic style.
    public func textFormat(
        fontFamily: String = "Segoe UI",
        fontSize: Float = 14,
        weight: Int,
        italic: Bool = false
    ) -> DWriteTextFormat? {
        let key = TextFormatKey(fontFamily: fontFamily, fontSize: fontSize, weight: weight, italic: italic)
        if let cached = textFormatCache[key] {
            return cached
        }

        guard let dwf = dwriteFactory else { return nil }
        var format: DWriteTextFormat?
        let hr = fontFamily.withCString(encodedAs: UTF16.self) { wstr in
            dwrite_CreateTextFormatWithWeight(dwf, wstr, fontSize, Int32(weight), italic ? 1 : 0, &format)
        }
        if hr >= 0, let fmt = format {
            dwrite_TextFormat_SetParagraphAlignment(fmt, 2) // vertically center
            textFormatCache[key] = fmt
            return fmt
        }
        return nil
    }

    /// Measure text and return (width, height) using DirectWrite.
    /// More accurate than GDI's GetTextExtentPoint32W.
    public func measureText(
        _ text: String,
        format: DWriteTextFormat,
        maxWidth: Float = 10000,
        maxHeight: Float = 10000
    ) -> (Float, Float) {
        guard let dwf = dwriteFactory else { return (0, 0) }
        var layout: DWriteTextLayout?
        let hr = text.withCString(encodedAs: UTF16.self) { wstr in
            dwrite_CreateTextLayout(dwf, wstr, UInt32(text.utf16.count), format, maxWidth, maxHeight, &layout)
        }
        guard hr >= 0, let layout = layout else { return (0, 0) }

        var w: Float = 0
        var h: Float = 0
        dwrite_TextLayout_GetMetrics(layout, &w, &h)
        dwrite_TextLayout_Release(layout)
        return (ceilf(w), ceilf(h))
    }

    /// Measure text with wrapping and optional line limit.
    public func measureTextStyled(
        _ text: String,
        format: DWriteTextFormat,
        maxWidth: Float = 10000,
        maxHeight: Float = 10000,
        maxLines: Int = 0
    ) -> (width: Float, height: Float, lineCount: Int) {
        guard let dwf = dwriteFactory else { return (0, 0, 0) }
        var w: Float = 0
        var h: Float = 0
        var lines: UINT32 = 0
        let hr = text.withCString(encodedAs: UTF16.self) { wstr in
            dwrite_MeasureTextStyled(
                dwf, wstr, UInt32(text.utf16.count), format,
                maxWidth, maxHeight, Int32(maxLines),
                &w, &h, &lines
            )
        }
        guard hr >= 0 else { return (0, 0, 0) }
        return (ceilf(w), ceilf(h), Int(lines))
    }

    /// Draw text onto a render target.
    public func drawText(
        _ text: String,
        target: D2DRenderTarget,
        format: DWriteTextFormat,
        brush: D2DBrush,
        x: Float, y: Float, width: Float, height: Float
    ) {
        text.withCString(encodedAs: UTF16.self) { wstr in
            d2d1_RenderTarget_DrawText(target, wstr, UInt32(text.utf16.count),
                                        format, brush, x, y, width, height)
        }
    }

    /// Draw styled text via IDWriteTextLayout with alignment, wrapping, line limits,
    /// ellipsis trimming, strikethrough, underline, and clipping.
    public func drawTextStyled(
        _ text: String,
        target: D2DRenderTarget,
        format: DWriteTextFormat,
        brush: D2DBrush,
        x: Float, y: Float, width: Float, height: Float,
        alignment: Int = 0,
        maxLines: Int = 0,
        strikethrough: Bool = false,
        underline: Bool = false
    ) {
        guard let dwf = dwriteFactory else {
            drawText(text, target: target, format: format, brush: brush, x: x, y: y, width: width, height: height)
            return
        }
        text.withCString(encodedAs: UTF16.self) { wstr in
            d2d1_RenderTarget_DrawTextStyled(
                target, dwf, wstr, UInt32(text.utf16.count),
                format, brush, x, y, width, height,
                Int32(alignment), Int32(maxLines),
                strikethrough ? 1 : 0, underline ? 1 : 0
            )
        }
    }

    // MARK: - Image loading (WIC)

    private var wicFactory: WICFactory?

    /// Load an image file (PNG, JPEG, BMP, GIF, TIFF, ICO) via WIC.
    /// Returns pixel data as 32bpp BGRA, along with dimensions.
    /// Caller is responsible for freeing the returned pixel buffer.
    public func loadImageFile(_ path: String) -> (pixels: UnsafeMutablePointer<UInt8>, width: UInt32, height: UInt32)? {
        // Lazy-init WIC factory
        if wicFactory == nil {
            var f: WICFactory?
            let hr = wic_CreateFactory(&f)
            if hr >= 0 { wicFactory = f }
        }
        guard let wic = wicFactory else { return nil }

        var w: UInt32 = 0
        var h: UInt32 = 0
        var pixels: UnsafeMutablePointer<UInt8>?

        let hr = path.withCString(encodedAs: UTF16.self) { wstr in
            wic_LoadImageFile(wic, wstr, &w, &h, &pixels)
        }

        guard hr >= 0, let px = pixels, w > 0, h > 0 else { return nil }
        return (px, w, h)
    }

    /// Create an HBITMAP from 32bpp BGRA pixel data.
    /// The returned HBITMAP must be freed with DeleteObject.
    public func createHBitmap(pixels: UnsafeMutablePointer<UInt8>, width: UInt32, height: UInt32) -> HBITMAP? {
        var bmi = BITMAPINFO()
        bmi.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        bmi.bmiHeader.biWidth = LONG(width)
        bmi.bmiHeader.biHeight = -LONG(height)  // top-down
        bmi.bmiHeader.biPlanes = 1
        bmi.bmiHeader.biBitCount = 32
        bmi.bmiHeader.biCompression = DWORD(BI_RGB)

        var ppvBits: UnsafeMutableRawPointer?
        let hBitmap = CreateDIBSection(nil, &bmi, UINT(DIB_RGB_COLORS), &ppvBits, nil, 0)

        if hBitmap != nil, let dest = ppvBits {
            let byteCount = Int(width) * Int(height) * 4
            memcpy(dest, pixels, byteCount)
        }

        return hBitmap
    }
}

// MARK: - Text format cache key

private struct TextFormatKey: Hashable {
    let fontFamily: String
    let fontSize: Float
    let weight: Int
    let italic: Bool
}
