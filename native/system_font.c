// Core Text bridge for Garnet::Text::SystemFont (macOS and iOS).
//
// Fonts are created at size 1, so metrics, positions and outlines are in em
// units. Shaping uses a CTLine, which applies kerning, ligatures, bidi
// ordering within the run and Core Text's font fallback; each glyph reports
// the font that supplies it.
#include <CoreFoundation/CoreFoundation.h>
#include <CoreText/CoreText.h>
#include <stdint.h>
#include <stdlib.h>

typedef void (*GarnetTextOutline)(void *, int32_t, float, float, float, float, float, float);
typedef void (*GarnetTextGlyph)(void *, void *, uint16_t, long, float, float, float, float);
typedef struct { void *context; GarnetTextOutline callback; } GarnetOutlineSink;

void *garnet_text_system_font_create(const char *name, int bold) {
    CTFontRef font;
    if (name) {
        CFStringRef family = CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
        if (!family) return NULL;
        CTFontRef base = CTFontCreateWithName(family, 1.0, NULL);
        CFRelease(family);
        if (!base) return NULL;
        // CTFontCreateWithName substitutes a default font for unknown names.
        CFStringRef actual = CTFontCopyFamilyName(base);
        CFStringRef full = CTFontCopyFullName(base);
        CFStringRef post = CTFontCopyPostScriptName(base);
        CFStringRef requested = CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
        int found = (actual && CFStringCompare(actual, requested, kCFCompareCaseInsensitive) == kCFCompareEqualTo) ||
                    (full && CFStringCompare(full, requested, kCFCompareCaseInsensitive) == kCFCompareEqualTo) ||
                    (post && CFStringCompare(post, requested, kCFCompareCaseInsensitive) == kCFCompareEqualTo);
        if (actual) CFRelease(actual);
        if (full) CFRelease(full);
        if (post) CFRelease(post);
        CFRelease(requested);
        if (!found) {
            CFRelease(base);
            return NULL;
        }
        font = base;
        if (bold) {
            CTFontRef heavy = CTFontCreateCopyWithSymbolicTraits(base, 1.0, NULL, kCTFontBoldTrait, kCTFontBoldTrait);
            if (heavy) {
                CFRelease(base);
                font = heavy;
            }
        }
    } else {
        font = CTFontCreateUIFontForLanguage(bold ? kCTFontUIFontEmphasizedSystem : kCTFontUIFontSystem, 1.0, NULL);
    }
    return (void *)font;
}

void garnet_text_system_font_retain(void *font) { CFRetain((CTFontRef)font); }

void garnet_text_system_font_release(void *font) { CFRelease((CTFontRef)font); }

void garnet_text_system_font_metrics(void *font, float *ascent, float *descent, float *leading) {
    *ascent = (float)CTFontGetAscent((CTFontRef)font);
    *descent = (float)CTFontGetDescent((CTFontRef)font);
    *leading = (float)CTFontGetLeading((CTFontRef)font);
}

// 1 when the font, or the font Core Text falls back to, has glyphs for the text.
int garnet_text_system_font_supports(void *font, const uint16_t *text, long length) {
    if (length <= 0) return 1;
    CGGlyph glyphs[2] = {0, 0};
    if (length <= 2 && CTFontGetGlyphsForCharacters((CTFontRef)font, text, glyphs, length)) return 1;
    CFStringRef string = CFStringCreateWithCharacters(NULL, text, length);
    if (!string) return 0;
    CTFontRef fallback = CTFontCreateForString((CTFontRef)font, string, CFRangeMake(0, length));
    CFRelease(string);
    if (!fallback) return 0;
    int found = length <= 2 && CTFontGetGlyphsForCharacters(fallback, text, glyphs, length);
    CFRelease(fallback);
    return found;
}

void garnet_text_system_font_shape(void *font, const uint16_t *text, long length, int rtl, void *context, GarnetTextGlyph sink) {
    if (length <= 0) return;
    CFStringRef string = CFStringCreateWithCharactersNoCopy(NULL, text, length, kCFAllocatorNull);
    CTWritingDirection direction = rtl ? kCTWritingDirectionRightToLeft : kCTWritingDirectionLeftToRight;
    CTParagraphStyleSetting setting = {kCTParagraphStyleSpecifierBaseWritingDirection, sizeof(direction), &direction};
    CTParagraphStyleRef style = CTParagraphStyleCreate(&setting, 1);
    const void *keys[] = {kCTFontAttributeName, kCTParagraphStyleAttributeName};
    const void *values[] = {font, style};
    CFDictionaryRef attributes = CFDictionaryCreate(NULL, keys, values, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFAttributedStringRef attributed = CFAttributedStringCreate(NULL, string, attributes);
    CTLineRef line = CTLineCreateWithAttributedString(attributed);
    CFArrayRef runs = CTLineGetGlyphRuns(line);
    for (CFIndex r = 0; r < CFArrayGetCount(runs); r++) {
        CTRunRef run = CFArrayGetValueAtIndex(runs, r);
        CTFontRef runFont = CFDictionaryGetValue(CTRunGetAttributes(run), kCTFontAttributeName);
        CFIndex count = CTRunGetGlyphCount(run);
        if (count <= 0) continue;
        CGGlyph *glyphs = malloc(sizeof(CGGlyph) * count);
        CGPoint *positions = malloc(sizeof(CGPoint) * count);
        CGSize *advances = malloc(sizeof(CGSize) * count);
        CFIndex *indices = malloc(sizeof(CFIndex) * count);
        CTRunGetGlyphs(run, CFRangeMake(0, 0), glyphs);
        CTRunGetPositions(run, CFRangeMake(0, 0), positions);
        CTRunGetAdvances(run, CFRangeMake(0, 0), advances);
        CTRunGetStringIndices(run, CFRangeMake(0, 0), indices);
        for (CFIndex i = 0; i < count; i++) {
            sink(context, (void *)(runFont ? runFont : font), glyphs[i], (long)indices[i],
                 (float)positions[i].x, (float)positions[i].y, (float)advances[i].width, (float)advances[i].height);
        }
        free(glyphs);
        free(positions);
        free(advances);
        free(indices);
    }
    CFRelease(line);
    CFRelease(attributed);
    CFRelease(attributes);
    CFRelease(style);
    CFRelease(string);
}

static void outlineElement(void *context, const CGPathElement *element) {
    const GarnetOutlineSink *sink = context;
    CGPoint a = CGPointZero, b = CGPointZero, c = CGPointZero;
    switch (element->type) {
        case kCGPathElementAddCurveToPoint: c = element->points[2]; /* fall through */
        case kCGPathElementAddQuadCurveToPoint: b = element->points[1]; /* fall through */
        case kCGPathElementMoveToPoint:
        case kCGPathElementAddLineToPoint: a = element->points[0]; break;
        case kCGPathElementCloseSubpath: break;
    }
    sink->callback(sink->context, (int32_t)element->type, (float)a.x, (float)-a.y, (float)b.x, (float)-b.y, (float)c.x, (float)-c.y);
}

void garnet_text_system_font_outline(void *font, uint16_t glyph, void *context, GarnetTextOutline callback) {
    CGPathRef path = CTFontCreatePathForGlyph((CTFontRef)font, glyph, NULL);
    if (path) {
        GarnetOutlineSink sink = {context, callback};
        CGPathApply(path, &sink, outlineElement);
        CGPathRelease(path);
    }
}
