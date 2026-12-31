--- Tests for VirtualLibrary:decryptIfNeeded and the decrypted book cache, using real files.

describe("VirtualLibrary:decryptIfNeeded", function()
    local REPLACED_MODULES = {
        "libs/libkoreader-lfs",
        "src/lib/drm/kobo_kdrm",
        "src/lib/drm/cache_manager",
        "src/virtual_library",
    }
    local BOOK_ID = "BOOK0001"
    local saved_modules = {}
    local fake_kdrm = {}
    local lfs, VirtualLibrary, UIManager
    local cache_dir, cache_path, temp_path, marker_path
    local virtual_library, decrypt_count

    setup(function()
        require("spec/helper")

        for _, name in ipairs(REPLACED_MODULES) do
            saved_modules[name] = package.loaded[name]
        end

        lfs = require("lfs")
        package.loaded["libs/libkoreader-lfs"] = lfs
        package.loaded["src/lib/drm/kobo_kdrm"] = fake_kdrm
        package.loaded["src/lib/drm/cache_manager"] = nil
        package.loaded["src/virtual_library"] = nil
        VirtualLibrary = require("src/virtual_library")
        UIManager = require("ui/uimanager")
    end)

    teardown(function()
        for _, name in ipairs(REPLACED_MODULES) do
            package.loaded[name] = saved_modules[name]
        end
    end)

    before_each(function()
        cache_dir = os.tmpname()
        os.remove(cache_dir)
        assert(lfs.mkdir(cache_dir))
        cache_path = cache_dir .. "/" .. BOOK_ID
        temp_path = cache_path .. ".tmp"
        marker_path = cache_path .. ".incomplete"
        decrypt_count = 0
        UIManager:_reset()

        virtual_library = VirtualLibrary:new({
            isBookEncrypted = function()
                return true
            end,
            isDrmDecryptionEnabled = function()
                return true
            end,
            getDrmCacheDir = function()
                return cache_dir
            end,
            getKoboPath = function()
                return cache_dir .. "/kobo"
            end,
            getDatabasePath = function()
                return cache_dir .. "/KoboReader.sqlite"
            end,
        })
    end)

    after_each(function()
        for _, path in ipairs({ cache_path, temp_path, marker_path }) do
            if not os.remove(path) then
                lfs.rmdir(path)
            end
        end
        assert(lfs.rmdir(cache_dir))
    end)

    local function writeFile(path, contents)
        local file = assert(io.open(path, "w"))
        file:write(contents)
        file:close()
    end

    local function readFile(path)
        local file = io.open(path, "r")
        if not file then
            return nil
        end

        local contents = file:read("*a")
        file:close()
        return contents
    end

    local function nextDecryption(contents, success, message)
        fake_kdrm.decryptBook = function(_, _, _, output_path)
            decrypt_count = decrypt_count + 1
            writeFile(output_path, contents)
            return success, message
        end
    end

    local function shownTexts()
        local texts = {}
        for _, call in ipairs(UIManager._show_calls) do
            table.insert(texts, call.text)
        end
        return table.concat(texts, "\n")
    end

    local function decrypt()
        return virtual_library:decryptIfNeeded(BOOK_ID)
    end

    it("leaves only the book at the cache path after a complete decryption", function()
        writeFile(cache_path, "")
        nextDecryption("whole book", true)

        assert.equals(cache_path, decrypt())
        assert.equals("whole book", readFile(cache_path))
        assert.is_nil(lfs.attributes(temp_path))
        assert.is_nil(lfs.attributes(marker_path))
    end)

    it("does not decrypt a completely cached book again", function()
        nextDecryption("whole book", true)

        decrypt()

        assert.equals(cache_path, decrypt())
        assert.equals(1, decrypt_count)
    end)

    it("removes the temporary file and keeps the cached file when decryption fails", function()
        writeFile(cache_path, "")
        nextDecryption("half a zip", false, "disk on fire")

        assert.is_nil(decrypt())
        assert.equals("", readFile(cache_path))
        assert.is_nil(lfs.attributes(temp_path))
        assert.truthy(shownTexts():find("disk on fire", 1, true))
    end)

    it("reports a failed rename and removes the temporary file", function()
        assert(lfs.mkdir(cache_path))
        nextDecryption("whole book", true)

        assert.is_nil(decrypt())
        assert.equals("directory", lfs.attributes(cache_path, "mode"))
        assert.is_nil(lfs.attributes(temp_path))
        assert.truthy(shownTexts():find("Failed to decrypt book", 1, true))
    end)

    it("marks an incomplete book before the rename", function()
        assert(lfs.mkdir(cache_path))
        nextDecryption("partial book", true, "Decrypted with 1 failures")

        decrypt()

        assert.equals("file", lfs.attributes(marker_path, "mode"))
    end)

    it("keeps the marker when a complete book cannot be renamed", function()
        assert(lfs.mkdir(cache_path))
        writeFile(marker_path, "")
        nextDecryption("whole book", true)

        decrypt()

        assert.equals("file", lfs.attributes(marker_path, "mode"))
    end)

    it("does not cache an incomplete book that cannot be marked", function()
        writeFile(cache_path, "")
        assert(lfs.mkdir(marker_path))
        nextDecryption("partial book", true, "Decrypted with 1 failures")

        assert.is_nil(decrypt())
        assert.equals("", readFile(cache_path))
        assert.is_nil(lfs.attributes(temp_path))
    end)

    it("opens an incomplete book with a warning and decrypts it again next time", function()
        nextDecryption("partial book", true, "Decrypted with 1 failures")

        assert.equals(cache_path, decrypt())
        assert.equals("partial book", readFile(cache_path))
        assert.truthy(shownTexts():find("could not be decrypted", 1, true))

        assert.equals(cache_path, decrypt())
        assert.equals(2, decrypt_count)
    end)

    it("keeps the incomplete book and its marker when the retry fails", function()
        nextDecryption("partial book", true, "Decrypted with 1 failures")
        decrypt()
        nextDecryption("half a zip", false, "disk on fire")

        assert.is_nil(decrypt())
        assert.equals("partial book", readFile(cache_path))
        assert.equals("file", lfs.attributes(marker_path, "mode"))
        assert.is_nil(lfs.attributes(temp_path))
    end)

    it("clears the marker once a later decryption is complete", function()
        nextDecryption("partial book", true, "Decrypted with 1 failures")
        decrypt()
        nextDecryption("whole book", true)

        assert.equals(cache_path, decrypt())
        assert.equals("whole book", readFile(cache_path))
        assert.is_nil(lfs.attributes(marker_path))

        decrypt()
        assert.equals(2, decrypt_count)
    end)
end)
