--- Unit tests for CacheManager module.

describe("CacheManager", function()
    local CacheManager
    local lfs

    local function uniquePath()
        local path = os.tmpname()
        os.remove(path)
        return path
    end

    setup(function()
        require("spec/helper")
        CacheManager = require("src/lib/drm/cache_manager")
        lfs = require("libs/libkoreader-lfs")
    end)

    before_each(function()
        lfs._clearFileStates()
    end)

    describe("ensureCachePath", function()
        it("leaves an existing cached file's contents unchanged", function()
            local full_path = uniquePath()
            local cache_dir, book_id = full_path:match("^(.*)/([^/]+)$")
            assert.is_not_nil(cache_dir)
            lfs._setFileState(cache_dir, { attributes = { mode = "directory" } })

            local writer = assert(io.open(full_path, "w"))
            writer:write("decrypted book contents")
            writer:close()

            local returned_path = CacheManager:ensureCachePath(book_id, cache_dir)
            assert.equals(full_path, returned_path)

            local reader = assert(io.open(full_path, "r"))
            local contents = reader:read("*a")
            reader:close()

            os.remove(full_path)

            assert.equals("decrypted book contents", contents)
        end)

        it("creates a missing cached file empty and returns its path", function()
            local full_path = uniquePath()
            local cache_dir, book_id = full_path:match("^(.*)/([^/]+)$")
            assert.is_not_nil(cache_dir)
            lfs._setFileState(cache_dir, { attributes = { mode = "directory" } })

            local returned_path = CacheManager:ensureCachePath(book_id, cache_dir)
            assert.equals(full_path, returned_path)

            local reader = assert(io.open(full_path, "r"))
            local contents = reader:read("*a")
            reader:close()

            os.remove(full_path)

            assert.equals("", contents)
        end)
    end)

    describe("temporary files and markers", function()
        local cache_dir, book_path, paths

        before_each(function()
            book_path = uniquePath()
            cache_dir = book_path:match("^(.*)/[^/]+$")
            paths = { book_path, book_path .. ".tmp", book_path .. ".incomplete" }

            local names = {}
            for _, path in ipairs(paths) do
                assert(io.open(path, "w")):close()
                table.insert(names, path:match("[^/]+$"))
            end

            lfs._setFileState(cache_dir, { attributes = { mode = "directory" } })
            lfs._setDirectoryContents(cache_dir, names)
        end)

        after_each(function()
            for _, path in ipairs(paths) do
                os.remove(path)
            end
        end)

        it("are not counted as books in the cache statistics", function()
            local stats = CacheManager:getCacheStats(cache_dir)

            assert.equals(1, stats.count)
            assert.equals(book_path, stats.books[1].path)
        end)

        it("are deleted by clearAll without being counted", function()
            local deleted, errors = CacheManager:clearAll(cache_dir)

            assert.equals(1, deleted)
            assert.equals(0, errors)
            for _, path in ipairs(paths) do
                assert.is_nil(io.open(path, "r"))
            end
        end)
    end)
end)
