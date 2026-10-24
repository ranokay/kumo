#import "KumoGfx.h"

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <QuickLookThumbnailing/QuickLookThumbnailing.h>

#include "megaapi.h"

#include <pthread.h>

#include <cctype>
#include <iostream>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

using namespace mega;

namespace {

using Clk = std::chrono::steady_clock;

const char *const kAppKey = "";
const char *const kUserAgent = "KumoGfxBench/0.1";
const char *const kAppGroup = "2W2K6387KJ.group.dev.ranokay.kumo.megaspike";
const char *const kScratchFolder = "Kumo research gfx";

// Extensions the processor claims. A narrow list keeps other uploads away from the processor,
// because the SDK's default of "all" sends every file to readBitmap.
const char *const kImageFormats = ".jpg.jpeg.png.heic.cr2.cr3.dng.nef.arw.tif.tiff.gif.bmp.webp.pdf.mov.mp4.m4v.3gp.avi.";
const char *const kVideoFormats = ".mov.mp4.m4v.3gp.avi.";

// readBitmap refuses paths under this prefix. Set by --skip-prefix, to test the download switch.
std::string gSkipPrefix;

// How ImageIO and QuickLook decode. Set by --decoder: "always" (ImageIO decodes the whole image),
// "ifabsent" (ImageIO takes a RAW file's embedded preview), or "quicklook" (QuickLook also renders RAW).
std::string gDecoder = "quicklook";

double elapsedMs(Clk::time_point since)
{
    return std::chrono::duration<double, std::milli>(Clk::now() - since).count();
}

std::string threadLabel()
{
    uint64_t tid = 0;
    pthread_threadid_np(nullptr, &tid);
    return std::string(pthread_main_np() ? "main" : "sdk") + "#" + std::to_string(tid);
}

std::string lowercaseExtension(const std::string &name)
{
    auto dot = name.rfind('.');
    if (dot == std::string::npos) {
        return "";
    }
    std::string ext = name.substr(dot + 1);
    for (auto &c : ext) {
        c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    }
    return ext;
}

// QuickLook renders PDFs and videos, and RAW files too with --decoder=quicklook. ImageIO decodes the rest.
bool renderedByQuickLook(const std::string &ext)
{
    if (ext == "pdf" || ext == "mov" || ext == "mp4" || ext == "m4v" || ext == "3gp" || ext == "avi") {
        return true;
    }
    return gDecoder == "quicklook" && (ext == "cr2" || ext == "cr3" || ext == "dng" || ext == "nef" || ext == "arw");
}

// ImageIO decodes at most 1000 px on the long side, with EXIF orientation applied.
CGImageRef decodeWithImageIO(const std::string &path)
{
    NSURL *url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:path.c_str()]];
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, nullptr);
    if (!source) {
        return nullptr;
    }
    // "always" decodes the whole image, RAW included. "ifabsent" takes a RAW file's embedded preview.
    NSString *decodeKey = gDecoder == "ifabsent" ? (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageIfAbsent
                                                 : (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways;
    NSDictionary *options = @{
        decodeKey: @YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @1000,
    };
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    return image;
}

// QuickLook returns the best representation that fits 1000 x 1000. It blocks like the SDK's own
// CoreGraphics processor (GfxProcCG.mm:238), with a timeout, because the SDK never times out a
// processor and one stuck call would hold up every later image.
CGImageRef renderWithQuickLook(const std::string &path)
{
    NSURL *url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:path.c_str()]];
    QLThumbnailGenerationRequest *request = [[QLThumbnailGenerationRequest alloc]
        initWithFileAtURL:url
                     size:CGSizeMake(1000, 1000)
                    scale:1.0
      representationTypes:QLThumbnailGenerationRequestRepresentationTypeThumbnail];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block CGImageRef image = nullptr;
    [QLThumbnailGenerator.sharedGenerator
        generateBestRepresentationForRequest:request
                           completionHandler:^(QLThumbnailRepresentation *representation, NSError *error) {
                               if (representation) {
                                   image = CGImageRetain(representation.CGImage);
                               }
                               dispatch_semaphore_signal(done);
                           }];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC)) != 0) {
        return nullptr;
    }
    return image;
}

// The processor the SDK calls on its gfx thread (gfx.cpp GfxProc::loop). Per file: readBitmap,
// then getBitmapDataSize and getBitmapData for the thumbnail and then the preview, then freeBitmap.
class KumoGfxProcessor : public MegaGfxProcessor {
public:
    ~KumoGfxProcessor() override { freeBitmap(); }

    bool readBitmap(const char *name, const char *path) override
    {
        freeBitmap();
        if (!gSkipPrefix.empty() && std::strncmp(path, gSkipPrefix.c_str(), gSkipPrefix.size()) == 0) {
            std::fprintf(stderr, "gfx refuse thread=%s path=%s\n", threadLabel().c_str(), path);
            return false;
        }
        auto start = Clk::now();
        bool quickLook = renderedByQuickLook(lowercaseExtension(name));
        @autoreleasepool {
            image_ = quickLook ? renderWithQuickLook(path) : decodeWithImageIO(path);
        }
        double readMs = elapsedMs(start);
        if (!image_) {
            std::fprintf(stderr, "gfx read-failed thread=%s name=%s via=%s read_ms=%.1f\n",
                         threadLabel().c_str(), name, quickLook ? "quicklook" : "imageio", readMs);
            return false;
        }
        width_ = static_cast<int>(CGImageGetWidth(image_));
        height_ = static_cast<int>(CGImageGetHeight(image_));
        std::fprintf(stderr, "gfx read thread=%s name=%s via=%s decoded=%dx%d read_ms=%.1f\n",
                     threadLabel().c_str(), name, quickLook ? "quicklook" : "imageio", width_, height_, readMs);
        return true;
    }

    int getWidth() override { return width_; }
    int getHeight() override { return height_; }

    // Scales the decoded bitmap to width x height, crops px,py,rw,rh and encodes JPEG at 0.85, the
    // quality of the SDK's FreeImage processor (freeimage.cpp:143). PNG only when the SDK's hint
    // allows it and the bitmap has alpha. The SDK copies the returned bytes with getBitmapData.
    int getBitmapDataSize(int width, int height, int px, int py, int rw, int rh, int hint) override
    {
        encoded_.clear();
        if (!image_ || width <= 0 || height <= 0 || rw <= 0 || rh <= 0) {
            return 0;
        }
        auto start = Clk::now();
        // Scale into RGBA first. The decoded image reports an alpha channel even when every pixel is
        // opaque, so PNG needs a pixel that isn't fully opaque, not just the channel.
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGContextRef rgba = CGBitmapContextCreate(nullptr, width, height, 8, 0, space, kCGImageAlphaPremultipliedLast);
        if (!rgba) {
            CGColorSpaceRelease(space);
            return 0;
        }
        CGContextSetInterpolationQuality(rgba, kCGInterpolationHigh);
        CGContextDrawImage(rgba, CGRectMake(0, 0, width, height), image_);
        CGImageRef scaled = CGBitmapContextCreateImage(rgba);
        bool transparent = hasTransparentPixel(rgba, width, height);
        CGContextRelease(rgba);
        bool png = (hint & MegaGfxProcessor::GFX_HINT_FORMAT_PNG) && transparent;
        if (!png) {
            // JPEG has no alpha, so composite the scaled image over white.
            CGContextRef white = CGBitmapContextCreate(nullptr, width, height, 8, 0, space, kCGImageAlphaNoneSkipLast);
            if (!white) {
                CGImageRelease(scaled);
                CGColorSpaceRelease(space);
                return 0;
            }
            CGContextSetRGBFillColor(white, 1, 1, 1, 1);
            CGContextFillRect(white, CGRectMake(0, 0, width, height));
            CGContextDrawImage(white, CGRectMake(0, 0, width, height), scaled);
            CGImageRelease(scaled);
            scaled = CGBitmapContextCreateImage(white);
            CGContextRelease(white);
        }
        CGColorSpaceRelease(space);
        CGImageRef cropped = CGImageCreateWithImageInRect(scaled, CGRectMake(px, py, rw, rh));
        CGImageRelease(scaled);
        double scaleMs = elapsedMs(start);

        NSMutableData *data = [NSMutableData data];
        CGImageDestinationRef destination = CGImageDestinationCreateWithData(
            (__bridge CFMutableDataRef)data, png ? CFSTR("public.png") : CFSTR("public.jpeg"), 1, nullptr);
        NSDictionary *properties = png ? nil : @{ (__bridge NSString *)kCGImageDestinationLossyCompressionQuality: @0.85 };
        CGImageDestinationAddImage(destination, cropped, (__bridge CFDictionaryRef)properties);
        bool ok = CGImageDestinationFinalize(destination);
        CFRelease(destination);
        CGImageRelease(cropped);
        if (!ok) {
            std::fprintf(stderr, "gfx encode-failed thread=%s\n", threadLabel().c_str());
            return 0;
        }
        encoded_.assign(static_cast<const char *>(data.bytes), data.length);
        std::fprintf(stderr, "gfx image thread=%s scaled=%dx%d crop=%d,%d+%dx%d format=%s bytes=%zu scale_ms=%.1f total_ms=%.1f\n",
                     threadLabel().c_str(), width, height, px, py, rw, rh, png ? "png" : "jpeg",
                     encoded_.size(), scaleMs, elapsedMs(start));
        return static_cast<int>(encoded_.size());
    }

    bool getBitmapData(char *bitmapData, size_t size) override
    {
        if (size != encoded_.size()) {
            return false;
        }
        std::memcpy(bitmapData, encoded_.data(), size);
        return true;
    }

    void freeBitmap() override
    {
        if (image_) {
            CGImageRelease(image_);
            image_ = nullptr;
        }
        width_ = height_ = 0;
        encoded_.clear();
    }

    const char *supportedImageFormats() override { return kImageFormats; }
    const char *supportedVideoFormats() override { return kVideoFormats; }

private:
    // True if any pixel of the premultiplied RGBA bitmap is not fully opaque.
    static bool hasTransparentPixel(CGContextRef context, int width, int height)
    {
        auto *pixels = static_cast<const uint8_t *>(CGBitmapContextGetData(context));
        size_t stride = CGBitmapContextGetBytesPerRow(context);
        for (int y = 0; y < height; ++y) {
            for (int x = 0; x < width; ++x) {
                if (pixels[y * stride + x * 4 + 3] != 255) {
                    return true;
                }
            }
        }
        return false;
    }

    CGImageRef image_ = nullptr;
    int width_ = 0;
    int height_ = 0;
    std::string encoded_;
};

// Completion state for the listeners. The SDK calls them on its own threads.
struct Outcome {
    std::mutex mutex;
    std::condition_variable cv;
    bool finished = false;
    int errorCode = 0;
    std::string errorText;
    MegaHandle handle = 0;
    long long transferred = 0;
    long long total = 0;
    Clk::time_point start = Clk::now();
    double firstByteMs = -1;
    double finishMs = -1;
};

class RequestWaiter : public MegaRequestListener {
public:
    Outcome outcome;

    void onRequestFinish(MegaApi *, MegaRequest *request, MegaError *error) override
    {
        std::lock_guard<std::mutex> lock(outcome.mutex);
        outcome.errorCode = error->getErrorCode();
        outcome.errorText = error->getErrorString();
        outcome.handle = request->getNodeHandle();
        outcome.finishMs = elapsedMs(outcome.start);
        outcome.finished = true;
        outcome.cv.notify_all();
    }

    void wait()
    {
        std::unique_lock<std::mutex> lock(outcome.mutex);
        outcome.cv.wait(lock, [this] { return outcome.finished; });
    }
};

class TransferWaiter : public MegaTransferListener {
public:
    Outcome outcome;

    void onTransferUpdate(MegaApi *, MegaTransfer *transfer) override
    {
        if (outcome.firstByteMs < 0 && transfer->getTransferredBytes() > 0) {
            outcome.firstByteMs = elapsedMs(outcome.start);
        }
    }

    void onTransferFinish(MegaApi *, MegaTransfer *transfer, MegaError *error) override
    {
        std::lock_guard<std::mutex> lock(outcome.mutex);
        outcome.errorCode = error->getErrorCode();
        outcome.errorText = error->getErrorString();
        outcome.handle = transfer->getNodeHandle();
        outcome.transferred = transfer->getTransferredBytes();
        outcome.total = transfer->getTotalBytes();
        outcome.finishMs = elapsedMs(outcome.start);
        outcome.finished = true;
        outcome.cv.notify_all();
    }

    void wait()
    {
        std::unique_lock<std::mutex> lock(outcome.mutex);
        outcome.cv.wait(lock, [this] { return outcome.finished; });
    }
};

// A MegaApi with the processor passed to its constructor. The SDK takes over the provider's
// implementation, and the caller frees the wrapper (megaapi.h:329). The processor must outlive the
// MegaApi, which is why the caller declares it first.
std::unique_ptr<MegaApi> makeApi(bool withProcessor, MegaGfxProcessor *processor, const std::string &basePath)
{
    if (!withProcessor) {
        return std::unique_ptr<MegaApi>(new MegaApi(kAppKey, basePath.c_str(), kUserAgent));
    }
    MegaGfxProvider *provider = MegaGfxProvider::createExternalInstance(processor);
    auto api = std::unique_ptr<MegaApi>(new MegaApi(kAppKey, provider, basePath.c_str(), kUserAgent));
    delete provider;
    return api;
}

std::string readFile(const std::string &path)
{
    NSData *data = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:path.c_str()]];
    if (!data) {
        return "";
    }
    return std::string(static_cast<const char *>(data.bytes), data.length);
}

void makeDirectory(const std::string &path)
{
    [[NSFileManager defaultManager] createDirectoryAtPath:[NSString stringWithUTF8String:path.c_str()]
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
}

std::string toString(CFStringRef string)
{
    return string ? std::string([(__bridge NSString *)string UTF8String]) : std::string("?");
}

// Pixel size, container type and byte size of an image on disk, read by ImageIO.
std::string describeImage(const std::string &path)
{
    NSURL *url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:path.c_str()]];
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, nullptr);
    if (!source) {
        return "unreadable";
    }
    CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, nullptr);
    std::string dims = image ? std::to_string(CGImageGetWidth(image)) + "x" + std::to_string(CGImageGetHeight(image)) : "?";
    if (image) {
        CGImageRelease(image);
    }
    std::string type = toString(CGImageSourceGetType(source));
    CFRelease(source);
    NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:[NSString stringWithUTF8String:path.c_str()] error:nil];
    return dims + " " + type + " " + std::to_string([attributes[NSFileSize] unsignedLongLongValue]) + "B";
}

std::string groupDirectory()
{
    NSURL *url = [[NSFileManager defaultManager]
        containerURLForSecurityApplicationGroupIdentifier:[NSString stringWithUTF8String:kAppGroup]];
    return url ? std::string(url.path.UTF8String) : std::string();
}

std::string spikeDirectory() { return groupDirectory() + "/megaspike"; }
// The sandboxed tool can't write to /tmp, so its outputs go in the app-group container.
std::string outputDirectory() { return spikeDirectory() + "/out"; }
std::string cachePath() { return spikeDirectory() + "/cache"; }
std::string sessionPath() { return spikeDirectory() + "/session"; }
std::string manifestPath() { return spikeDirectory() + "/gfx-uploads.txt"; }

// Prints one line the shell can grep. The processor's own lines go to stderr.
void report(const std::string &fields)
{
    std::printf("result %s\n", fields.c_str());
    std::fflush(stdout);
}

std::string flag(bool value) { return value ? "1" : "0"; }

struct Options {
    bool noGfx = false;
    bool disableGfx = false;
};

// Fires when the SDK has caught up with the server's changes. Until then the node tree can lag
// behind a change another session made, such as a removal.
class NodesCurrentWaiter : public MegaGlobalListener {
public:
    void onEvent(MegaApi *, MegaEvent *event) override
    {
        if (event->getType() == MegaEvent::EVENT_NODES_CURRENT) {
            std::lock_guard<std::mutex> lock(mutex_);
            current_ = true;
            cv_.notify_all();
        }
    }

    bool wait(std::chrono::seconds timeout)
    {
        std::unique_lock<std::mutex> lock(mutex_);
        return cv_.wait_for(lock, timeout, [this] { return current_; });
    }

private:
    std::mutex mutex_;
    std::condition_variable cv_;
    bool current_ = false;
};

// Logs in with the saved session and waits until the node tree matches the server.
bool login(MegaApi &api)
{
    std::string session = readFile(sessionPath());
    if (session.empty()) {
        std::fprintf(stderr, "no saved session at %s; run ./run.sh login first\n", sessionPath().c_str());
        return false;
    }
    NodesCurrentWaiter current;
    api.addGlobalListener(&current);
    RequestWaiter resume;
    api.fastLogin(session.c_str(), &resume);
    resume.wait();
    if (resume.outcome.errorCode) {
        std::fprintf(stderr, "fastLogin failed: %s (%d)\n", resume.outcome.errorText.c_str(), resume.outcome.errorCode);
        api.removeGlobalListener(&current);
        return false;
    }
    RequestWaiter nodes;
    api.fetchNodes(&nodes);
    nodes.wait();
    bool caughtUp = current.wait(std::chrono::seconds(60));
    api.removeGlobalListener(&current);
    if (!caughtUp) {
        std::fprintf(stderr, "nodes not current after 60 s\n");
    }
    return nodes.outcome.errorCode == 0 && caughtUp;
}

// Returns a node the caller owns. "share:NAME" names an inshare folder, and "cloud:/path" or a
// bare path names a node in the Cloud Drive.
MegaNode *resolveParent(MegaApi &api, const std::string &spec)
{
    if (spec.rfind("share:", 0) == 0) {
        std::string name = spec.substr(std::strlen("share:"));
        std::unique_ptr<MegaNodeList> shares(api.getInShares());
        for (size_t i = 0; shares && i < shares->size(); ++i) {
            MegaNode *node = shares->get(static_cast<int>(i));
            if (name == node->getName()) {
                return node->copy();
            }
        }
        return nullptr;
    }
    std::string path = spec.rfind("cloud:", 0) == 0 ? spec.substr(std::strlen("cloud:")) : spec;
    return api.getNodeByPath(path.c_str());
}

// Creates the scratch folder under the root the first time, and returns it.
MegaNode *ensureScratchFolder(MegaApi &api)
{
    std::string path = std::string("/") + kScratchFolder;
    if (MegaNode *existing = api.getNodeByPath(path.c_str())) {
        return existing;
    }
    std::unique_ptr<MegaNode> root(api.getRootNode());
    RequestWaiter created;
    api.createFolder(kScratchFolder, root.get(), &created);
    created.wait();
    if (created.outcome.errorCode) {
        std::fprintf(stderr, "createFolder failed: %s\n", created.outcome.errorText.c_str());
        return nullptr;
    }
    return api.getNodeByPath(path.c_str());
}

struct UploadResult {
    int errorCode = 0;
    std::string errorText;
    double firstByteMs = -1;
    double finishMs = -1;
    long long transferred = 0;
    long long total = 0;
};

// Uploads with a fresh modification time, so the SDK doesn't reuse an existing node with the same
// fingerprint (a server-side copy would carry that node's attributes).
UploadResult uploadFile(MegaApi &api, const std::string &localPath, MegaNode *parent, const std::string &cloudName)
{
    TransferWaiter waiter;
    waiter.outcome.start = Clk::now();
// The overload that takes a name and an mtime is deprecated in favour of MegaUploadOptions. This
// spike needs the mtime, so it keeps the older call.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    api.startUpload(localPath.c_str(), parent, cloudName.c_str(), static_cast<int64_t>(std::time(nullptr)),
                    nullptr, false, false, nullptr, &waiter);
#pragma clang diagnostic pop
    waiter.wait();
    const Outcome &o = waiter.outcome;
    return UploadResult{o.errorCode, o.errorText, o.firstByteMs, o.finishMs, o.transferred, o.total};
}

// Downloads one image attribute into the output directory and describes it.
std::string fetchImage(MegaApi &api, MegaNode *node, bool thumbnail, const std::string &label)
{
    makeDirectory(outputDirectory());
    std::string path = outputDirectory() + "/" + label + (thumbnail ? "-thumbnail.jpg" : "-preview.jpg");
    [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:path.c_str()] error:nil];
    RequestWaiter waiter;
    if (thumbnail) {
        api.getThumbnail(node, path.c_str(), &waiter);
    } else {
        api.getPreview(node, path.c_str(), &waiter);
    }
    waiter.wait();
    if (waiter.outcome.errorCode) {
        return "error " + waiter.outcome.errorText;
    }
    return path + " " + describeImage(path);
}

void appendManifest(MegaHandle handle)
{
    std::string line = std::to_string(handle) + "\n";
    NSString *path = [NSString stringWithUTF8String:manifestPath().c_str()];
    NSFileHandle *file = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!file) {
        [[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil];
        file = [NSFileHandle fileHandleForWritingAtPath:path];
    }
    [file seekToEndOfFile];
    [file writeData:[NSData dataWithBytes:line.data() length:line.size()]];
    [file closeFile];
}

class Bench {
public:
    Bench(std::vector<std::string> positional, Options options) : args_(std::move(positional)), options_(options) {}

    int run(const std::string &command)
    {
        if (command == "render") return render();
        if (command == "shares") return shares();
        if (command == "upload") return upload(false);
        if (command == "fallback") return upload(true);
        if (command == "download") return download();
        if (command == "attach") return attach();
        if (command == "cleanup") return cleanup();
        if (command == "list") return list();
        if (command == "owner-remove") return ownerRemove();
        std::fprintf(stderr, "unknown command %s\n", command.c_str());
        return 2;
    }

private:
    // gfx render <file>: createThumbnail and createPreview on the calling thread, no login.
    int render()
    {
        if (args_.size() < 1) return 2;
        std::string file = args_[0];
        makeDirectory(outputDirectory());
        std::string label = [[[NSURL fileURLWithPath:[NSString stringWithUTF8String:file.c_str()]] lastPathComponent] UTF8String];
        std::string thumb = outputDirectory() + "/render-" + label + "-thumbnail.jpg";
        std::string preview = outputDirectory() + "/render-" + label + "-preview.jpg";
        std::string scratch = std::string(NSTemporaryDirectory().UTF8String) + "kumo-gfx-render-cache";
        makeDirectory(scratch);
        KumoGfxProcessor processor;
        auto api = makeApi(true, &processor, scratch);
        auto t0 = Clk::now();
        bool thumbOk = api->createThumbnail(file.c_str(), thumb.c_str());
        double thumbMs = elapsedMs(t0);
        t0 = Clk::now();
        bool previewOk = api->createPreview(file.c_str(), preview.c_str());
        double previewMs = elapsedMs(t0);
        report("op=render file=" + label + " thumb_ok=" + flag(thumbOk) + " thumb_ms=" + std::to_string(thumbMs) +
               " thumb=" + describeImage(thumb) + " preview_ok=" + flag(previewOk) +
               " preview_ms=" + std::to_string(previewMs) + " preview=" + describeImage(preview));
        return 0;
    }

    int shares()
    {
        KumoGfxProcessor processor;
        auto api = makeApi(!options_.noGfx, &processor, cachePath());
        if (!login(*api)) return 1;
        std::unique_ptr<MegaNodeList> list(api->getInShares());
        for (size_t i = 0; list && i < list->size(); ++i) {
            MegaNode *node = list->get(static_cast<int>(i));
            report("op=share name=" + std::string(node->getName()) + " access=" + std::to_string(api->getAccess(node)) +
                   " handle=" + std::to_string(node->getHandle()));
        }
        return 0;
    }

    // gfx upload <file> <parent> <name>. Parent is "cloud:scratch" (created if missing),
    // "share:NAME" or a Cloud Drive path. "fallback" also disables the processor for the upload,
    // renders with createThumbnail and createPreview, and attaches the results with setThumbnail
    // and setPreview.
    int upload(bool fallback)
    {
        if (args_.size() < 3) return 2;
        std::string localPath = args_[0];
        std::string label = [[[NSURL fileURLWithPath:[NSString stringWithUTF8String:localPath.c_str()]] lastPathComponent] UTF8String];
        KumoGfxProcessor processor;
        auto api = makeApi(!options_.noGfx, &processor, cachePath());
        if (options_.disableGfx || fallback) {
            api->disableGfxFeatures(true);
        }
        if (!login(*api)) return 1;
        std::unique_ptr<MegaNode> parent(args_[1] == "cloud:scratch" ? ensureScratchFolder(*api) : resolveParent(*api, args_[1]));
        if (!parent) {
            std::fprintf(stderr, "parent %s not found\n", args_[1].c_str());
            return 1;
        }
        std::string cloudName = args_[2];
        std::string mode = options_.noGfx ? "none" : (fallback || options_.disableGfx ? "disabled" : "on");
        // A node already under this name means the SDK makes a new Version (or overwrites, with
        // versioning off), so record the prior node first.
        std::unique_ptr<MegaNode> prior(api->getChildNode(parent.get(), cloudName.c_str()));
        UploadResult up = uploadFile(*api, localPath, parent.get(), cloudName);
        std::unique_ptr<MegaNode> node(api->getChildNode(parent.get(), cloudName.c_str()));
        if (node) {
            appendManifest(node->getHandle());
        }
        report("op=upload gfx=" + mode + " file=" + label + " name=" + cloudName +
               " error=" + std::to_string(up.errorCode) + " first_byte_ms=" + std::to_string(up.firstByteMs) +
               " finish_ms=" + std::to_string(up.finishMs) + " transferred=" + std::to_string(up.transferred) +
               " total=" + std::to_string(up.total) +
               " thumb=" + flag(node && node->hasThumbnail()) + " preview=" + flag(node && node->hasPreview()) +
               " prior=" + std::to_string(prior ? prior->getHandle() : 0) + " node=" + std::to_string(node ? node->getHandle() : 0) +
               " versions=" + std::to_string(node ? api->getNumVersions(node.get()) : -1));
        if (node && node->hasThumbnail()) report("op=fetch kind=thumbnail " + fetchImage(*api, node.get(), true, label + "-" + mode));
        if (node && node->hasPreview()) report("op=fetch kind=preview " + fetchImage(*api, node.get(), false, label + "-" + mode));
        if (fallback && node) {
            std::string thumb = outputDirectory() + "/fallback-" + label + "-thumbnail.jpg";
            std::string preview = outputDirectory() + "/fallback-" + label + "-preview.jpg";
            auto t0 = Clk::now();
            bool thumbOk = api->createThumbnail(localPath.c_str(), thumb.c_str());
            double thumbMs = elapsedMs(t0);
            t0 = Clk::now();
            bool previewOk = api->createPreview(localPath.c_str(), preview.c_str());
            double previewMs = elapsedMs(t0);
            RequestWaiter setThumb;
            api->setThumbnail(node.get(), thumb.c_str(), &setThumb);
            setThumb.wait();
            double setThumbMs = setThumb.outcome.finishMs;
            RequestWaiter setPreview;
            api->setPreview(node.get(), preview.c_str(), &setPreview);
            setPreview.wait();
            report("op=fallback render_thumb_ok=" + flag(thumbOk) + " render_thumb_ms=" + std::to_string(thumbMs) +
                   " render_preview_ok=" + flag(previewOk) + " render_preview_ms=" + std::to_string(previewMs) +
                   " set_thumb_error=" + std::to_string(setThumb.outcome.errorCode) + " set_thumb_ms=" + std::to_string(setThumbMs) +
                   " set_preview_error=" + std::to_string(setPreview.outcome.errorCode) + " set_preview_ms=" + std::to_string(setPreview.outcome.finishMs));
        }
        return up.errorCode ? 1 : 0;
    }

    // gfx download <cloudPath> <localDir>. The download runs with whatever processor flags the
    // options give. Then the bench polls the node until it shows a thumbnail and a preview, or 120 s.
    int download()
    {
        if (args_.size() < 2) return 2;
        KumoGfxProcessor processor;
        auto api = makeApi(!options_.noGfx, &processor, cachePath());
        if (options_.disableGfx) {
            api->disableGfxFeatures(true);
        }
        if (!login(*api)) return 1;
        std::unique_ptr<MegaNode> node(api->getNodeByPath(args_[0].c_str()));
        if (!node) {
            std::fprintf(stderr, "no node at %s\n", args_[0].c_str());
            return 1;
        }
        MegaHandle handle = node->getHandle();
        std::string mode = options_.noGfx ? "none" : (options_.disableGfx ? "disabled" : "on");
        std::string skip = gSkipPrefix.empty() ? "-" : gSkipPrefix;
        bool beforeThumb = node->hasThumbnail(), beforePreview = node->hasPreview();
        std::string leaf = [[[NSURL fileURLWithPath:[NSString stringWithUTF8String:args_[0].c_str()]] lastPathComponent] UTF8String];
        // The SDK decides on the local file's extension (transfer.cpp:1272), so the mode goes before it.
        size_t dot = leaf.rfind('.');
        std::string stem = dot == std::string::npos ? leaf : leaf.substr(0, dot);
        std::string extension = dot == std::string::npos ? "" : leaf.substr(dot);
        std::string local = args_[1] + "/" + stem + "-" + mode + extension;
        [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:local.c_str()] error:nil];

        TransferWaiter download;
        download.outcome.start = Clk::now();
        // Collision check ASSUMESAME and resolution OVERWRITE (megaapi.h:7134, 7149). The target was just removed.
        api->startDownload(node.get(), local.c_str(), nullptr, nullptr, false, nullptr, 1, 1, false, &download);
        download.wait();
        Clk::time_point downloaded = Clk::now();
        double downloadMs = download.outcome.finishMs;

        double thumbSeenMs = -1, previewSeenMs = -1;
        auto deadline = Clk::now() + std::chrono::seconds(120);
        while (Clk::now() < deadline && (thumbSeenMs < 0 || previewSeenMs < 0)) {
            std::unique_ptr<MegaNode> now(api->getNodeByHandle(handle));
            if (now) {
                if (thumbSeenMs < 0 && now->hasThumbnail()) thumbSeenMs = elapsedMs(downloaded);
                if (previewSeenMs < 0 && now->hasPreview()) previewSeenMs = elapsedMs(downloaded);
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(250));
        }
        report("op=download gfx=" + mode + " skip=" + skip + " file=" + leaf + " download_error=" + std::to_string(download.outcome.errorCode) +
               " download_ms=" + std::to_string(downloadMs) + " before_thumb=" + flag(beforeThumb) + " before_preview=" + flag(beforePreview) +
               " thumb_attached_ms=" + std::to_string(thumbSeenMs) + " preview_attached_ms=" + std::to_string(previewSeenMs));
        return 0;
    }

    // gfx attach <cloudPath> <thumbnail> <preview>: setThumbnail and setPreview, with no processor.
    int attach()
    {
        if (args_.size() < 3) return 2;
        KumoGfxProcessor processor;
        auto api = makeApi(false, &processor, cachePath());
        if (!login(*api)) return 1;
        std::unique_ptr<MegaNode> node(api->getNodeByPath(args_[0].c_str()));
        if (!node) return 1;
        RequestWaiter thumb;
        api->setThumbnail(node.get(), args_[1].c_str(), &thumb);
        thumb.wait();
        RequestWaiter preview;
        api->setPreview(node.get(), args_[2].c_str(), &preview);
        preview.wait();
        report("op=attach thumb_error=" + std::to_string(thumb.outcome.errorCode) + " thumb_ms=" + std::to_string(thumb.outcome.finishMs) +
               " preview_error=" + std::to_string(preview.outcome.errorCode) + " preview_ms=" + std::to_string(preview.outcome.finishMs));
        return 0;
    }

    // gfx list <parent>: every child of a folder, with its images and versions.
    int list()
    {
        if (args_.size() < 1) return 2;
        KumoGfxProcessor processor;
        auto api = makeApi(false, &processor, cachePath());
        if (!login(*api)) return 1;
        std::unique_ptr<MegaNode> parent(resolveParent(*api, args_[0]));
        if (!parent) return 1;
        std::unique_ptr<MegaNodeList> children(api->getChildren(parent.get()));
        for (size_t i = 0; children && i < children->size(); ++i) {
            MegaNode *child = children->get(static_cast<int>(i));
            report("op=child name=" + std::string(child->getName()) + " handle=" + std::to_string(child->getHandle()) +
                   " thumb=" + flag(child->hasThumbnail()) + " preview=" + flag(child->hasPreview()) +
                   " versions=" + std::to_string(api->getNumVersions(child)));
        }
        return 0;
    }

    // gfx owner-remove <handle>...: a read/write Shared folder member can't delete its own uploads
    // (the removal fails with access denied), so the folder's owner removes them. This logs in as the
    // owner with email and password on stdin, in a cache of its own, removes the handles and logs out.
    int ownerRemove()
    {
        std::string email, password;
        if (!std::getline(std::cin, email) || !std::getline(std::cin, password)) {
            std::fprintf(stderr, "expected the owner's email and password on stdin\n");
            return 2;
        }
        std::string cache = spikeDirectory() + "/owner-cache";
        makeDirectory(cache);
        KumoGfxProcessor processor;
        auto api = makeApi(false, &processor, cache);
        RequestWaiter in;
        api->login(email.c_str(), password.c_str(), &in);
        in.wait();
        if (in.outcome.errorCode) {
            std::fprintf(stderr, "owner login failed: %s (%d)\n", in.outcome.errorText.c_str(), in.outcome.errorCode);
            return 1;
        }
        RequestWaiter nodes;
        api->fetchNodes(&nodes);
        nodes.wait();
        for (size_t i = 0; i < args_.size(); ++i) {
            std::unique_ptr<MegaNode> node(api->getNodeByHandle(std::stoull(args_[i])));
            if (!node) {
                report("op=owner-remove handle=" + args_[i] + " status=gone");
                continue;
            }
            RequestWaiter removed;
            api->remove(node.get(), &removed);
            removed.wait();
            report("op=owner-remove handle=" + args_[i] + " name=" + std::string(node->getName()) +
                   " error=" + std::to_string(removed.outcome.errorCode));
        }
        RequestWaiter out;
        api->logout(&out);
        out.wait();
        [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:cache.c_str()] error:nil];
        return 0;
    }

    // gfx cleanup: removes every node the bench uploaded (recorded in the manifest) and the scratch folder.
    int cleanup()
    {
        KumoGfxProcessor processor;
        auto api = makeApi(false, &processor, cachePath());
        if (!login(*api)) return 1;
        std::string manifest = readFile(manifestPath());
        size_t start = 0;
        while (start < manifest.size()) {
            size_t end = manifest.find('\n', start);
            if (end == std::string::npos) end = manifest.size();
            std::string line = manifest.substr(start, end - start);
            start = end + 1;
            if (line.empty()) continue;
            std::unique_ptr<MegaNode> node(api->getNodeByHandle(std::stoull(line)));
            if (!node) {
                report("op=cleanup handle=" + line + " status=gone");
                continue;
            }
            RequestWaiter removed;
            api->remove(node.get(), &removed);
            removed.wait();
            report("op=cleanup handle=" + line + " error=" + std::to_string(removed.outcome.errorCode));
        }
        std::unique_ptr<MegaNode> scratch(api->getNodeByPath((std::string("/") + kScratchFolder).c_str()));
        if (scratch) {
            RequestWaiter removed;
            api->remove(scratch.get(), &removed);
            removed.wait();
            report("op=cleanup folder=" + std::string(kScratchFolder) + " error=" + std::to_string(removed.outcome.errorCode));
        }
        [[NSFileManager defaultManager] removeItemAtPath:[NSString stringWithUTF8String:manifestPath().c_str()] error:nil];
        return 0;
    }

    std::vector<std::string> args_;
    Options options_;
};

} // namespace

@implementation KumoGfxBench

+ (int)runWithArguments:(NSArray<NSString *> *)arguments
{
    @autoreleasepool {
        std::vector<std::string> args;
        for (NSString *argument in arguments) {
            args.push_back(argument.UTF8String);
        }
        if (args.empty()) {
            std::fprintf(stderr, "usage: gfx render <file>\n"
                                 "       gfx shares [--no-gfx]\n"
                                 "       gfx upload <file> <cloud:scratch|share:NAME|path> <name> [--no-gfx] [--disable-gfx]\n"
                                 "       gfx fallback <file> <cloud:scratch|share:NAME|path> <name>\n"
                                 "       gfx download <cloudPath> <localDir> [--no-gfx] [--disable-gfx] [--skip-prefix=P]\n"
                                 "       gfx attach <cloudPath> <thumbnail> <preview>\n"
                                 "       gfx cleanup\n");
            return 2;
        }
        std::string command = args.front();
        Options options;
        std::vector<std::string> positional;
        for (size_t i = 1; i < args.size(); ++i) {
            if (args[i] == "--no-gfx") {
                options.noGfx = true;
            } else if (args[i] == "--disable-gfx") {
                options.disableGfx = true;
            } else if (args[i].rfind("--skip-prefix=", 0) == 0) {
                gSkipPrefix = args[i].substr(std::strlen("--skip-prefix="));
            } else if (args[i].rfind("--decoder=", 0) == 0) {
                gDecoder = args[i].substr(std::strlen("--decoder="));
            } else {
                positional.push_back(args[i]);
            }
        }
        Bench bench(positional, options);
        int status = bench.run(command);
        std::fflush(stdout);
        return status;
    }
}

@end
