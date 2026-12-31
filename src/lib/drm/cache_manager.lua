--- Kobo DRM Cache Manager
--- Manages cached decrypted books to avoid re-decrypting on every access.
---
--- This module handles:
--- 1. Checking if a decrypted book exists in cache
--- 2. Getting cache path for a book
--- 3. Clearing cache (all or specific books)

local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local CacheManager = {}

local TEMP_SUFFIX = ".tmp"
local INCOMPLETE_SUFFIX = ".incomplete"

---
--- Check whether a file in the cache directory is a book, not a temporary file or marker.
--- @param file_name string: Name of a file in the cache directory
--- @return boolean: True if the file is a book
local function isBookFile(file_name)
    return file_name:sub(-#TEMP_SUFFIX) ~= TEMP_SUFFIX and file_name:sub(-#INCOMPLETE_SUFFIX) ~= INCOMPLETE_SUFFIX
end

---
--- Move a decrypted temporary file onto its cache path.
--- An incomplete book is marked before the rename and a complete one unmarked after it, so a crash
--- in between only causes another decryption.
--- @param temp_path string: Path of the decrypted temporary file
--- @param cache_path string: Path of the cached book
--- @param warning string|nil: Why the book is incomplete, nil if it is complete
--- @return boolean: True if the book is at its cache path
--- @return string|nil: Error message on failure, otherwise the warning
local function moveIntoCache(temp_path, cache_path, warning)
    local marker_path = cache_path .. INCOMPLETE_SUFFIX

    if warning then
        local marker, marker_err = io.open(marker_path, "w")
        if not marker then
            return false, marker_err
        end
        marker:close()
    end

    local renamed, rename_err = os.rename(temp_path, cache_path)
    if not renamed then
        return false, rename_err
    end

    if not warning then
        os.remove(marker_path)
    end

    return true, warning
end

---
--- Ensure cache directory exists, create if necessary.
--- @param cache_dir string: Cache directory path
--- @return boolean: True if directory exists or was created successfully
function CacheManager:ensureCacheDir(cache_dir)
    local attr = lfs.attributes(cache_dir)

    if attr and attr.mode == "directory" then
        return true
    end

    if attr then
        logger.warn("CacheManager: Cache path exists but is not a directory:", cache_dir)
        return false
    end

    logger.dbg("CacheManager: Creating cache directory:", cache_dir)

    local parent = cache_dir:match("^(.+)/[^/]+$")
    if parent and not lfs.attributes(parent) then
        local success = self:ensureCacheDir(parent)
        if not success then
            return false
        end
    end

    local success, err = lfs.mkdir(cache_dir)
    if not success then
        logger.warn("CacheManager: Failed to create cache directory:", err)
        return false
    end

    return true
end

---
--- Get cache path for a book.
--- @param book_id string: Book Content ID
--- @param cache_dir string: Cache directory path
--- @return string: Full path to cached book file
function CacheManager:getCachePath(book_id, cache_dir)
    cache_dir = cache_dir or self:get_default_cache_dir()
    return cache_dir .. "/" .. book_id
end

---
--- Ensure cache file path exists, create directories if necessary.
--- @param book_id string: Book Content ID
--- @param cache_dir string|nil: Cache directory path (optional)
--- @return string|nil: Full path to cached book file or nil on failure
function CacheManager:ensureCachePath(book_id, cache_dir)
    cache_dir = cache_dir or self:get_default_cache_dir()
    local full_path = self:getCachePath(book_id, cache_dir)

    local success = self:ensureCacheDir(cache_dir)
    if not success then
        return nil
    end

    logger.dbg("CacheManager: Ensuring cache file exists:", full_path)

    local file = io.open(full_path, "a")
    if file then
        file:close()
    end

    return full_path
end

---
--- Decrypt a book into a temporary file and move it into the cache only if decryption succeeded.
--- @param book_id string: Book UUID
--- @param cache_dir string: Cache directory path
--- @param decrypt function: Writes the book to the given path, returns like KoboKDRM:decryptBook
--- @return boolean: True if the book is at its cache path
--- @return string|nil: Error message on failure, otherwise the warning of an incomplete book
function CacheManager:storeDecryptedBook(book_id, cache_dir, decrypt)
    local cache_path = self:getCachePath(book_id, cache_dir)
    local temp_path = cache_path .. TEMP_SUFFIX

    local success, message = decrypt(temp_path)
    if success then
        success, message = moveIntoCache(temp_path, cache_path, message)
    end

    if not success then
        os.remove(temp_path)
    end

    return success, message
end

---
--- Check if a completely decrypted book exists in cache.
--- @param book_id string: Book UUID
--- @param cache_dir string|nil: Cache directory path (optional)
--- @return boolean: True if cached file exists
--- @return string|nil: Cache file path if exists
function CacheManager:hasCachedBook(book_id, cache_dir)
    local cache_path = self:getCachePath(book_id, cache_dir)
    local attr = lfs.attributes(cache_path)

    if lfs.attributes(cache_path .. INCOMPLETE_SUFFIX) then
        return false, nil
    end

    if attr and attr.mode == "file" and attr.size > 0 then
        logger.dbg("CacheManager: Found cached book:", cache_path)
        return true, cache_path
    end

    return false, nil
end

---
--- Get cache statistics.
--- @param cache_dir string|nil: Cache directory path (optional)
--- @return table: Statistics with count and total_size
function CacheManager:getCacheStats(cache_dir)
    cache_dir = cache_dir or self:get_default_cache_dir()

    local stats = {
        count = 0,
        total_size = 0,
        books = {},
    }

    local attr = lfs.attributes(cache_dir)
    if not attr or attr.mode ~= "directory" then
        return stats
    end

    for file in lfs.dir(cache_dir) do
        if file ~= "." and file ~= ".." then
            local file_path = cache_dir .. "/" .. file
            local file_attr = lfs.attributes(file_path)

            if file_attr and file_attr.mode == "file" and isBookFile(file) then
                stats.count = stats.count + 1
                stats.total_size = stats.total_size + file_attr.size

                table.insert(stats.books, {
                    id = file,
                    path = file_path,
                    size = file_attr.size,
                })
            end
        end
    end

    logger.dbg("CacheManager: Cache stats - count:", stats.count, "total_size:", stats.total_size)
    return stats
end

---
--- Clear all books from cache.
--- @param cache_dir string|nil: Cache directory path (optional)
--- @return number: Number of books deleted, temporary files and markers are deleted but not counted
--- @return number: Number of errors
function CacheManager:clearAll(cache_dir)
    cache_dir = cache_dir or self:get_default_cache_dir()

    local deleted_count = 0
    local error_count = 0

    local attr = lfs.attributes(cache_dir)
    if not attr or attr.mode ~= "directory" then
        logger.dbg("CacheManager: Cache directory doesn't exist, nothing to clear")
        return 0, 0
    end

    logger.dbg("CacheManager: Clearing all cached books from:", cache_dir)

    for file in lfs.dir(cache_dir) do
        if file ~= "." and file ~= ".." then
            local file_path = cache_dir .. "/" .. file
            local file_attr = lfs.attributes(file_path)

            if file_attr and file_attr.mode == "file" then
                local success, err = os.remove(file_path)
                if not success then
                    logger.warn("CacheManager: Failed to delete:", file_path, err)
                    error_count = error_count + 1
                elseif isBookFile(file) then
                    deleted_count = deleted_count + 1
                end
            end
        end
    end

    logger.info("CacheManager: Cleared", deleted_count, "cached books")
    if error_count > 0 then
        logger.warn("CacheManager:", error_count, "errors during cache clear")
    end

    return deleted_count, error_count
end

return CacheManager
