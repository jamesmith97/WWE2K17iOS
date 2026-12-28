#include "texture_mods.h"

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#include <os/proc.h>
#endif

#include <algorithm>
#include <array>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <mutex>
#include <optional>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

#include <rex/logging/log_category.h>

#include "packed_picture.h"

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Weverything"
#define STB_IMAGE_STATIC
#define STB_IMAGE_IMPLEMENTATION
#define STBI_ONLY_PNG
#define STBI_ONLY_JPEG
#define STBI_ONLY_TGA
#define STBI_NO_STDIO
#define STBI_MAX_DIMENSIONS 4096
#include "stb/stb_image.h"
#pragma clang diagnostic pop

// In the build's stb_image_write.c. Its header does not declare it.
extern "C" unsigned char* stbi_write_png_to_mem(const unsigned char* pixels, int stride, int width,
                                                int height, int channels, int* length);

namespace texture_mods {
namespace {

using texture_files::GuestLevel;
using texture_files::Picture;

// Smaller textures are not worth a file, and the console packs them another way.
constexpr uint32_t kSmallestDump = 64;
// A texture whose contents changed this often is a film or the like.
constexpr unsigned kMostContents = 6;
// Bytes that wait to be written. A texture beyond this is written when it loads again.
constexpr size_t kDumpBacklog = 256 << 20;
// Left for the game when a picture loads, and how long the GPU may still use one after its last use.
constexpr size_t kFreeMemory = 700 << 20;
constexpr CFTimeInterval kKeepSeconds = 2;
// What must be free besides for a picture that is not compressed yet.
constexpr size_t kPlainFreeMemory = 300 << 20;
// Pictures no texture uses stay, up to this many bytes and while this much memory is left: the game
// drops and loads the same textures again within a match.
constexpr size_t kIdleBytes = 128 << 20;
constexpr size_t kIdleFreeMemory = 1100 << 20;
// What the compressed pictures may take in storage, and what must stay free there.
constexpr uint64_t kStoredBytes = uint64_t(2) << 30;
constexpr uint64_t kFreeStorage = uint64_t(3) << 29;

struct Replacement {
  enum class State { kFile, kLoading, kReady, kFailed };
  std::string path;
  State state = State::kFile;
  id<MTLTexture> texture = nil;
  unsigned users = 0;
  std::map<uint32_t, id<MTLTexture>> views;  // By swizzle.
};

struct Retired {
  CFTimeInterval at;
  std::vector<id<MTLTexture>> textures;
};

struct Used {
  uint64_t hash = 0;
  unsigned contents = 0;
  Replacement* replacement = nullptr;
};

struct Finished {
  Replacement* replacement;
  id<MTLTexture> texture;  // Owned. Nil if the picture could not be used.
};

struct State {
  // Command thread only. Replacements stay where they are: the map's nodes do not move.
  std::unordered_map<uint64_t, Replacement> replacements;
  std::unordered_map<const void*, Used> used;
  std::vector<Retired> retired;
  std::vector<Replacement*> idle;  // Loaded, but in no texture's place. Oldest first.
  size_t idleBytes = 0;
  std::string dumpFolder;
  NSString* packedFolder = nil;
  std::unordered_set<uint64_t> dumped;
  id<MTLDevice> device = nil;
  std::array<dispatch_queue_t, 2> loading{};  // Used in turn.
  size_t nextLoading = 0;
  dispatch_queue_t packing = nullptr;
  dispatch_queue_t dumping = nullptr;

  std::atomic<size_t> dumpBacklog{0};
  std::atomic<bool> anyFinished{false};
  std::mutex mutex;
  std::vector<Finished> finished;  // Under the mutex.

  std::atomic<unsigned> waiting{0};
  std::atomic<uint64_t> loaded{0};
  std::atomic<uint64_t> loadedBytes{0};
  std::atomic<uint64_t> heldBytes{0};
};

// The hash a file's name begins with, or false.
bool HashOf(NSString* name, uint64_t* hash) {
  const char* text = name.UTF8String;
  if (!text || std::strlen(text) < 16) {
    return false;
  }
  const std::string digits(text, 16);
  if (digits.find_first_not_of("0123456789abcdefABCDEF") != std::string::npos) {
    return false;
  }
  *hash = std::strtoull(digits.c_str(), nullptr, 16);
  return true;
}

// Removes the compressed pictures unused for longest where they take more than their share.
void TrimPacked(NSString* folder) {
  NSArray<NSURLResourceKey>* keys = @[ NSURLContentModificationDateKey, NSURLFileSizeKey ];
  NSArray<NSURL*>* files =
      [NSFileManager.defaultManager contentsOfDirectoryAtURL:[NSURL fileURLWithPath:folder]
                                  includingPropertiesForKeys:keys
                                                     options:0
                                                       error:nil];
  uint64_t total = 0;
  struct Kept {
    double used;
    uint64_t size;
    NSURL* file;
  };
  std::vector<Kept> kept;
  for (NSURL* file in files) {
    NSDictionary<NSURLResourceKey, id>* values = [file resourceValuesForKeys:keys error:nil];
    kept.push_back({[values[NSURLContentModificationDateKey] timeIntervalSince1970],
                    [values[NSURLFileSizeKey] unsignedLongLongValue], file});
    total += kept.back().size;
  }
  REXLOG_INFO("Mods: {} compressed pictures kept, {} MB", kept.size(), total >> 20);
  std::sort(kept.begin(), kept.end(),
            [](const Kept& a, const Kept& b) { return a.used < b.used; });
  for (const Kept& oldest : kept) {
    if (total <= kStoredBytes) {
      break;
    }
    if ([NSFileManager.defaultManager removeItemAtURL:oldest.file error:nil]) {
      total -= oldest.size;
    }
  }
}

State* Create() {
  const char* mods = std::getenv("REX_METAL_MODS");
  const char* dump = std::getenv("REX_METAL_DUMP");
  if (!(mods && *mods) && !(dump && *dump)) {
    return nullptr;
  }
  @autoreleasepool {
    State* state = new State;
    NSFileManager* files = NSFileManager.defaultManager;
    if (mods && *mods) {
      NSString* folder = [NSString stringWithUTF8String:mods];
      NSSet* kinds = [NSSet setWithObjects:@"png", @"jpg", @"jpeg", @"tga", @"dds", nil];
      NSArray* paths = [[files enumeratorAtPath:folder].allObjects
          sortedArrayUsingSelector:@selector(compare:)];
      for (NSString* path in paths) {
        uint64_t hash;
        if ([kinds containsObject:path.pathExtension.lowercaseString] &&
            HashOf(path.lastPathComponent, &hash)) {
          Replacement& replacement = state->replacements[hash];
          if (replacement.path.empty()) {
            replacement.path = [folder stringByAppendingPathComponent:path].fileSystemRepresentation;
          }
        }
      }
      REXLOG_INFO("Mods: {} texture pictures of {} files", state->replacements.size(), paths.count);
    }
    if (dump && *dump) {
      NSString* folder = [NSString stringWithUTF8String:dump];
      if ([files createDirectoryAtPath:folder
              withIntermediateDirectories:YES
                               attributes:nil
                                    error:nil]) {
        state->dumpFolder = dump;
        for (NSString* name in [files contentsOfDirectoryAtPath:folder error:nil]) {
          uint64_t hash;
          if (HashOf(name, &hash)) {
            state->dumped.insert(hash);
          }
        }
        REXLOG_INFO("Mods: writing the game's textures, {} already written", state->dumped.size());
      }
    }
    state->device = MTLCreateSystemDefaultDevice();
    // Not in the game's way: a wrestler's pictures take a good part of a second to decode, which at
    // a higher class can happen on a fast core that the game's threads need.
    for (dispatch_queue_t& queue : state->loading) {
      queue = dispatch_queue_create(
          "texture mods", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,
                                                                  QOS_CLASS_UTILITY, 0));
    }
    state->dumping = dispatch_queue_create(
        "texture dump",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    state->packing = dispatch_queue_create(
        "texture packing",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    // iOS may empty this folder. The pictures in it are made again from the mods.
    state->packedFolder = [[NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask,
                                                                YES).firstObject
        stringByAppendingPathComponent:@"ModPictures"] retain];
    [NSFileManager.defaultManager createDirectoryAtPath:state->packedFolder
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
    dispatch_async(state->packing, ^{
      @autoreleasepool {
        TrimPacked(state->packedFolder);
      }
    });
    return state;
  }
}

State* Current() {
  static State* const state = Create();
  return state;
}

bool HasMemoryFor(size_t bytes) {
#if TARGET_OS_IPHONE
  return os_proc_available_memory() > kFreeMemory + bytes;
#else
  return true;
#endif
}

// The picture of a mod, or nothing.
std::optional<Picture> Read(const std::string& path, NSData* file, bool bgra) {
  const auto* bytes = static_cast<const uint8_t*>(file.bytes);
  Picture picture;
  int width = 0, height = 0, channels = 0;
  if (auto dds = texture_files::DecodeDds(bytes, file.length)) {
    picture = std::move(*dds);
  } else if (stbi_uc* pixels = stbi_load_from_memory(bytes, int(file.length), &width, &height,
                                                     &channels, 4)) {
    picture.width = uint32_t(width);
    picture.height = uint32_t(height);
    picture.rgba.assign(pixels, pixels + size_t(width) * height * 4);
    stbi_image_free(pixels);
  } else {
    REXLOG_WARN("Mods: not a picture this can use (4096x4096 at most, DDS without BC7): {}", path);
    return std::nullopt;
  }
  if (bgra) {
    // The game's own texture has its red and blue this way round, which its views undo.
    for (size_t i = 0; i < picture.rgba.size(); i += 4) {
      std::swap(picture.rgba[i], picture.rgba[i + 2]);
    }
  }
  return picture;
}

bool HasStorageFor(NSString* folder, size_t bytes) {
  NSDictionary* values = [NSFileManager.defaultManager attributesOfFileSystemForPath:folder
                                                                               error:nil];
  return [values[NSFileSystemFreeSize] unsignedLongLongValue] > kFreeStorage + bytes;
}

// Where the compressed picture of a mod is kept.
NSString* PackedPath(const std::string& path, bool bgra, NSString* folder) {
  NSString* source = [NSString stringWithUTF8String:path.c_str()];
  NSDictionary* attributes = [NSFileManager.defaultManager attributesOfItemAtPath:source error:nil];
  // Another picture under the same name has another size or time.
  NSString* name = [NSString
      stringWithFormat:@"%@-%llx-%llx%@.wpk", [source.lastPathComponent substringToIndex:16],
                       attributes.fileSize,
                       (long long)(attributes.fileModificationDate.timeIntervalSince1970 * 1000),
                       bgra ? @"-b" : @""];
  return [folder stringByAppendingPathComponent:name];
}

std::optional<Picture> ReadFile(const std::string& path, bool bgra) {
  NSData* file = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:path.c_str()]
                                        options:NSDataReadingMappedIfSafe
                                          error:nil];
  if (!file.length || file.length > INT32_MAX) {
    REXLOG_WARN("Mods: cannot read {}", path);
    return std::nullopt;
  }
  return Read(path, file, bgra);
}

id<MTLTexture> NewTexture(id<MTLDevice> device, MTLPixelFormat format, uint32_t width,
                          uint32_t height, NSUInteger levels) {
  MTLTextureDescriptor* descriptor = [MTLTextureDescriptor new];
  descriptor.textureType = MTLTextureType2DArray;
  descriptor.pixelFormat = format;
  descriptor.width = width;
  descriptor.height = height;
  descriptor.mipmapLevelCount = levels;
  descriptor.usage = MTLTextureUsageShaderRead;
  descriptor.storageMode = MTLStorageModeShared;
  id<MTLTexture> texture = [device newTextureWithDescriptor:descriptor];
  [descriptor release];
  return texture;
}

// The picture as it is, owned by the caller, or nil if it cannot be used or memory is short.
id<MTLTexture> LoadPlain(id<MTLDevice> device, const std::string& path, bool bgra) {
  auto picture = ReadFile(path, bgra);
  if (!picture || !HasMemoryFor(picture->rgba.size() * 4 / 3 + kPlainFreeMemory)) {
    return nil;
  }
  id<MTLTexture> texture =
      NewTexture(device, MTLPixelFormatRGBA8Unorm, picture->width, picture->height,
                 32 - __builtin_clz(std::max(picture->width, picture->height)));
  for (NSUInteger level = 0; level < texture.mipmapLevelCount; ++level) {
    if (level) {
      picture = texture_files::Halve(*picture);
    }
    [texture replaceRegion:MTLRegionMake2D(0, 0, picture->width, picture->height)
               mipmapLevel:level
                     slice:0
                 withBytes:picture->rgba.data()
               bytesPerRow:picture->width * 4
             bytesPerImage:0];
  }
  return texture;
}

// A compressed picture with all its levels, owned by the caller, or nil.
id<MTLTexture> LoadPacked(id<MTLDevice> device, const std::string& path, const uint8_t* bytes,
                          size_t size) {
  const auto levels = packed_picture::Unpack(bytes, size);
  if (!levels) {
    return nil;
  }
  // Short of memory, the picture does without its largest levels.
  size_t first = 0;
  while (!HasMemoryFor((*levels)[first].size * 4 / 3)) {
    if ((*levels)[first].width < 256 || (*levels)[first].height < 256) {
      REXLOG_WARN("Mods: no memory left for {}", path);
      return nil;
    }
    ++first;
  }
  id<MTLTexture> texture =
      NewTexture(device, MTLPixelFormatASTC_4x4_LDR, (*levels)[first].width,
                 (*levels)[first].height, levels->size() - first);
  for (NSUInteger i = 0; i < texture.mipmapLevelCount; ++i) {
    const packed_picture::Level& level = (*levels)[first + i];
    [texture replaceRegion:MTLRegionMake2D(0, 0, level.width, level.height)
               mipmapLevel:i
                     slice:0
                 withBytes:level.data
               bytesPerRow:level.rowBytes
             bytesPerImage:0];
  }
  return texture;
}

void Finish(State* state, Replacement* replacement, id<MTLTexture> texture) {
  std::lock_guard lock(state->mutex);
  state->finished.push_back({replacement, texture});
  state->anyFinished.store(true, std::memory_order_release);
}

// Compresses a picture, keeps it for the next time, and has it take the plain one's place.
void StartPacking(State* state, Replacement* replacement, bool bgra) {
  dispatch_async(state->packing, ^{
    @autoreleasepool {
      const std::string& path = replacement->path;
      std::vector<uint8_t> bytes;
      if (auto picture = ReadFile(path, bgra)) {
        bytes = packed_picture::Pack(std::move(*picture));
        if (bytes.empty()) {
          REXLOG_WARN("Mods: cannot compress {}", path);
        }
      }
      if (!bytes.empty() && HasStorageFor(state->packedFolder, bytes.size())) {
        [[NSData dataWithBytesNoCopy:bytes.data() length:bytes.size() freeWhenDone:NO]
            writeToFile:PackedPath(path, bgra, state->packedFolder)
             atomically:YES];
      }
      Finish(state, replacement, LoadPacked(state->device, path, bytes.data(), bytes.size()));
    }
  });
}

void StartLoading(State* state, Replacement* replacement, bool bgra) {
  replacement->state = Replacement::State::kLoading;
  ++state->waiting;
  dispatch_async(state->loading[state->nextLoading++ % state->loading.size()], ^{
    @autoreleasepool {
      NSString* kept = PackedPath(replacement->path, bgra, state->packedFolder);
      NSData* packed = [NSData dataWithContentsOfFile:kept
                                              options:NSDataReadingMappedAlways
                                                error:nil];
      id<MTLTexture> texture =
          LoadPacked(state->device, replacement->path, static_cast<const uint8_t*>(packed.bytes),
                     packed.length);
      if (texture) {
        [NSFileManager.defaultManager setAttributes:@{NSFileModificationDate : [NSDate date]}
                                       ofItemAtPath:kept
                                              error:nil];
        Finish(state, replacement, texture);
      } else {
        // The first time the plain picture shows at once, as compressing takes seconds.
        texture = LoadPlain(state->device, replacement->path, bgra);
        if (texture) {
          Finish(state, replacement, texture);
        }
        StartPacking(state, replacement, bgra);
      }
      --state->waiting;
      ++state->loaded;
      state->loadedBytes += texture.allocatedSize;
    }
  });
}

// Takes a picture no texture uses out of memory, after the GPU is done.
void Retire(State* state, Replacement* replacement) {
  Retired retired{CACurrentMediaTime(), {replacement->texture}};
  for (const auto& [swizzle, view] : replacement->views) {
    retired.textures.push_back(view);
  }
  replacement->views.clear();
  replacement->texture = nil;
  replacement->state = Replacement::State::kFile;
  state->retired.push_back(std::move(retired));
}

// Keeps a loaded picture that no texture uses, in the place of the ones unused for longest.
void Keep(State* state, Replacement* replacement) {
  state->idle.push_back(replacement);
  state->idleBytes += replacement->texture.allocatedSize;
  while (!state->idle.empty() &&
         (state->idleBytes > kIdleBytes || !HasMemoryFor(kIdleFreeMemory - kFreeMemory))) {
    Replacement* oldest = state->idle.front();
    state->idle.erase(state->idle.begin());
    state->idleBytes -= oldest->texture.allocatedSize;
    Retire(state, oldest);
    if (state->idleBytes <= kIdleBytes) {
      break;  // Memory comes back only when the GPU is done, so one at a time.
    }
  }
}

// Gives up a texture's picture.
bool Drop(State* state, Used& used) {
  Replacement* replacement = std::exchange(used.replacement, nullptr);
  if (!replacement) {
    return false;
  }
  const bool shown = replacement->texture != nil;
  if (--replacement->users == 0 && shown) {
    Keep(state, replacement);
  }
  return shown;
}

void Dump(State* state, uint64_t hash, const GuestLevel& level) {
  if (state->dumpBacklog.load(std::memory_order_relaxed) > kDumpBacklog ||
      !HasMemoryFor(level.size) ||
      !state->dumped.insert(hash).second) {
    return;
  }
  state->dumpBacklog += level.size;
  // The game may write over its memory at once.
  auto* data = new std::vector<uint8_t>(level.data, level.data + level.size);
  GuestLevel copy = level;
  char name[96];
  std::snprintf(name, sizeof(name), "/%016llx_%ux%u_%s.png", static_cast<unsigned long long>(hash),
                level.width, level.height, texture_files::Name(level.format));
  NSString* path = [[NSString alloc] initWithUTF8String:(state->dumpFolder + name).c_str()];
  dispatch_async(state->dumping, ^{
    @autoreleasepool {
      GuestLevel owned = copy;
      owned.data = data->data();
      if (const auto picture = texture_files::DecodeGuest(owned)) {
        int length = 0;
        if (unsigned char* png = stbi_write_png_to_mem(picture->rgba.data(),
                                                       int(picture->width * 4), int(picture->width),
                                                       int(picture->height), 4, &length)) {
          [[NSData dataWithBytesNoCopy:png length:NSUInteger(length) freeWhenDone:YES]
              writeToFile:path
               atomically:YES];
        }
      }
      delete data;
      [path release];
      state->dumpBacklog -= owned.size;
    }
  });
}

}  // namespace

bool Active() { return Current() != nullptr; }

bool Loaded(const void* texture, uint64_t hash, const GuestLevel& level) {
  State* state = Current();
  const auto found = state->replacements.find(hash);
  const bool replaced = found != state->replacements.end();
  const bool dump = !state->dumpFolder.empty() && std::min(level.width, level.height) >= kSmallestDump;
  if (!replaced && !dump) {
    return LoadedOther(texture);
  }
  Used& used = state->used[texture];
  if (used.hash != hash) {
    used.hash = hash;
    ++used.contents;
  }
  if (dump && used.contents <= kMostContents) {
    Dump(state, hash, level);
  }
  Replacement* replacement = replaced ? &found->second : nullptr;
  if (used.replacement == replacement) {
    return false;
  }
  bool changed = Drop(state, used);
  if (replacement) {
    used.replacement = replacement;
    if (replacement->users++ == 0 && replacement->texture) {
      std::erase(state->idle, replacement);
      state->idleBytes -= replacement->texture.allocatedSize;
    }
    if (replacement->state == Replacement::State::kFile) {
      StartLoading(state, replacement, level.format == texture_files::Format::kBgra8);
    }
    changed |= replacement->texture != nil;
  }
  return changed;
}

bool LoadedOther(const void* texture) {
  State* state = Current();
  const auto used = state->used.find(texture);
  return used != state->used.end() && Drop(state, used->second);
}

void Destroyed(const void* texture) {
  State* state = Current();
  const auto used = state->used.find(texture);
  if (used != state->used.end()) {
    Drop(state, used->second);
    state->used.erase(used);
  }
}

bool Poll() {
  State* state = Current();
  if (!state->retired.empty() &&
      CACurrentMediaTime() - state->retired.front().at > kKeepSeconds) {
    // The first is the picture itself, the others are views of it.
    state->heldBytes -= state->retired.front().textures.front().allocatedSize;
    for (id<MTLTexture> texture : state->retired.front().textures) {
      [texture release];
    }
    state->retired.erase(state->retired.begin());
  }
  if (!state->anyFinished.load(std::memory_order_acquire)) {
    return false;
  }
  std::vector<Finished> finished;
  {
    std::lock_guard lock(state->mutex);
    finished.swap(state->finished);
    state->anyFinished.store(false, std::memory_order_relaxed);
  }
  bool changed = false;
  for (const Finished& item : finished) {
    Replacement* replacement = item.replacement;
    if (!item.texture) {
      if (!replacement->texture && replacement->state == Replacement::State::kLoading) {
        replacement->state = Replacement::State::kFailed;
      }
      continue;
    }
    const bool packed = item.texture.pixelFormat == MTLPixelFormatASTC_4x4_LDR;
    if (replacement->state == Replacement::State::kFile ||
        (replacement->texture &&
         (!packed || replacement->texture.pixelFormat == MTLPixelFormatASTC_4x4_LDR))) {
      // The compressed picture came after the plain one was given up, or two of a kind.
      [item.texture release];
      continue;
    }
    if (replacement->texture) {
      if (!replacement->users) {
        std::erase(state->idle, replacement);
        state->idleBytes -= replacement->texture.allocatedSize;
      }
      Retire(state, replacement);
    }
    replacement->texture = item.texture;
    replacement->state = Replacement::State::kReady;
    state->heldBytes += item.texture.allocatedSize;
    if (replacement->users) {
      changed = true;
    } else {
      // The game was done with the texture first.
      Keep(state, replacement);
    }
  }
  return changed;
}

Loads Counted() {
  State* state = Current();
  return state ? Loads{state->loaded, state->loadedBytes, state->waiting, state->heldBytes} : Loads{};
}

void* View(const void* texture, const uint8_t* swizzle) {
  State* state = Current();
  const auto used = state->used.find(texture);
  if (used == state->used.end() || !used->second.replacement ||
      !used->second.replacement->texture) {
    return nullptr;
  }
  Replacement& replacement = *used->second.replacement;
  uint32_t key;
  std::memcpy(&key, swizzle, 4);
  id<MTLTexture>& view = replacement.views[key];
  if (!view) {
    id<MTLTexture> whole = replacement.texture;
    view = [whole newTextureViewWithPixelFormat:whole.pixelFormat
                                    textureType:MTLTextureType2DArray
                                         levels:NSMakeRange(0, whole.mipmapLevelCount)
                                         slices:NSMakeRange(0, 1)
                                        swizzle:MTLTextureSwizzleChannelsMake(
                                                    MTLTextureSwizzle(swizzle[0]),
                                                    MTLTextureSwizzle(swizzle[1]),
                                                    MTLTextureSwizzle(swizzle[2]),
                                                    MTLTextureSwizzle(swizzle[3]))];
  }
  return view;
}

}  // namespace texture_mods
