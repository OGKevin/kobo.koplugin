--- Tests for the hooks installed by patches/2-kobo-virtual-library-startup.lua.
---
--- The real patch runs in its own environment, so the require() it replaces is not the global one.

describe("kobo virtual library startup patch", function()
    local PATCH = "patches/2-kobo-virtual-library-startup.lua"
    local DEFAULT_CACHE_DIR = "/tmp/kobo.koplugin.cache"
    local lfs, DataStorage, util
    local koreader_root
    local saved_settings = {}
    local file_sizes

    setup(function()
        require("spec/helper")
        lfs = require("lfs")
        DataStorage = require("datastorage")
        util = require("util")

        koreader_root = os.tmpname()
        os.remove(koreader_root)
        assert(lfs.mkdir(koreader_root))
        assert(lfs.mkdir(koreader_root .. "/patches"))
        assert(lfs.mkdir(koreader_root .. "/plugins"))
        assert(lfs.link(lfs.currentdir(), koreader_root .. "/plugins/kobo.koplugin", true))
        assert(lfs.link(lfs.currentdir() .. "/" .. PATCH, koreader_root .. "/" .. PATCH, true))
    end)

    teardown(function()
        os.remove(koreader_root .. "/" .. PATCH)
        os.remove(koreader_root .. "/plugins/kobo.koplugin")
        lfs.rmdir(koreader_root .. "/patches")
        lfs.rmdir(koreader_root .. "/plugins")
        lfs.rmdir(koreader_root)
    end)

    before_each(function()
        file_sizes = {}
        saved_settings.kobo_plugin = G_reader_settings:readSetting("kobo_plugin")
        saved_settings.document_metadata_folder = G_reader_settings:readSetting("document_metadata_folder")
        stub(util, "partialMD5", function(path)
            return (path:gsub("/", "_"))
        end)
    end)

    after_each(function()
        G_reader_settings:saveSetting("kobo_plugin", saved_settings.kobo_plugin)
        G_reader_settings:saveSetting("document_metadata_folder", saved_settings.document_metadata_folder)
        util.partialMD5:revert()
    end)

    --- Mirrors the sidecar naming rules of KOReader's frontend/docsettings.lua.
    local function createDocSettings()
        local DocSettings = {}

        function DocSettings:getSidecarDir(doc_path, force_location)
            local path = doc_path:match("(.*)%.") or doc_path
            local location = force_location or G_reader_settings:readSetting("document_metadata_folder", "doc")
            if location == "dir" then
                path = DataStorage:getDocSettingsDir() .. path
            elseif location == "hash" then
                local hash = util.partialMD5(doc_path)
                path = DataStorage:getDocSettingsHashDir() .. "/" .. hash:sub(1, 2) .. "/" .. hash
            end
            return path .. ".sdr"
        end

        function DocSettings.getSidecarFilename(doc_path)
            return "metadata." .. (doc_path:match(".*%.(.+)") or "_") .. ".lua"
        end

        return DocSettings
    end

    local function createDocumentRegistry()
        return {
            known_providers = { kepubdocument = "kepub provider" },
            hasProvider = function()
                return "original answer"
            end,
            getProvider = function()
                return "original provider"
            end,
        }
    end

    --- Runs the real patch and returns the require() it installs.
    local function loadPatch(plugin_settings)
        G_reader_settings:saveSetting("kobo_plugin", plugin_settings)

        local modules = {
            ["libs/libkoreader-lfs"] = {
                attributes = function(path)
                    return file_sizes[path] and { mode = "file", size = file_sizes[path] }
                end,
            },
            ["document/documentregistry"] = createDocumentRegistry(),
            ["docsettings"] = createDocSettings(),
        }
        local env = setmetatable({
            require = function(name)
                return modules[name] or require(name)
            end,
        }, { __index = _G })
        env._G = env

        local chunk = assert(loadfile(koreader_root .. "/" .. PATCH))
        setfenv(chunk, env)
        chunk()

        return env.require
    end

    local function drmSettings(cache_dir)
        return { enable_virtual_library = true, enable_drm_decryption = true, drm_cache_dir = cache_dir }
    end

    local function assertHandled(registry, file)
        assert.is_true(registry:hasProvider(file))
        assert.equals("kepub provider", registry:getProvider(file))
    end

    local function assertNotHandled(registry, file)
        assert.equals("original answer", registry:hasProvider(file))
        assert.equals("original provider", registry:getProvider(file))
    end

    describe("document provider", function()
        local BOOK = "/tmp/drm cache/BOOK0001"

        local function loadRegistry(plugin_settings)
            return loadPatch(plugin_settings)("document/documentregistry")
        end

        it("handles a non-empty cache file", function()
            file_sizes[BOOK] = 10

            assertHandled(loadRegistry(drmSettings("/tmp/drm cache")), BOOK)
        end)

        it("ignores an empty placeholder", function()
            file_sizes[BOOK] = 0

            assertNotHandled(loadRegistry(drmSettings("/tmp/drm cache")), BOOK)
        end)

        it("ignores a missing cache file", function()
            assertNotHandled(loadRegistry(drmSettings("/tmp/drm cache")), BOOK)
        end)

        it("ignores a cache file when decryption is disabled", function()
            file_sizes[BOOK] = 10
            local settings = drmSettings("/tmp/drm cache")
            settings.enable_drm_decryption = false

            assertNotHandled(loadRegistry(settings), BOOK)
        end)

        it("ignores unrelated files", function()
            local registry = loadRegistry(drmSettings("/tmp/drm cache"))

            for _, file in ipairs({ "/tmp/elsewhere/BOOK0001", BOOK .. ".tmp", BOOK .. ".incomplete" }) do
                file_sizes[file] = 10
                assertNotHandled(registry, file)
            end
        end)

        it("uses the default cache directory when none is set", function()
            file_sizes[DEFAULT_CACHE_DIR .. "/BOOK0001"] = 10

            assertHandled(loadRegistry(drmSettings(nil)), DEFAULT_CACHE_DIR .. "/BOOK0001")
        end)

        it("accepts a cache directory with a trailing slash", function()
            file_sizes[BOOK] = 10

            assertHandled(loadRegistry(drmSettings("/tmp/drm cache/")), BOOK)
        end)
    end)

    describe("sidecar of a cached DRM book", function()
        local BOOKS = { DEFAULT_CACHE_DIR .. "/BOOK0001", DEFAULT_CACHE_DIR .. "/BOOK0002" }

        local function loadStartupDocSettings()
            return loadPatch(drmSettings(nil))("docsettings")
        end

        local function loadPluginDocSettings()
            local VirtualLibrary = require("src/virtual_library")
            local virtual_library = VirtualLibrary:new({
                getKepubPath = function()
                    return "/mnt/onboard/.kobo/kepub"
                end,
                getAccessibleBooks = function()
                    return {
                        { id = "BOOK0001", filepath = BOOKS[1], metadata = { title = "One" } },
                        { id = "BOOK0002", filepath = BOOKS[2], metadata = { title = "Two" } },
                    }
                end,
            })
            virtual_library.isActive = function()
                return true
            end
            virtual_library:buildPathMappings()

            local DocSettings = createDocSettings()
            local DocSettingsExt = require("src/docsettings_ext")
            DocSettingsExt:init(virtual_library)
            DocSettingsExt:apply(DocSettings)

            return DocSettings
        end

        for _, location in ipairs({ "doc", "dir", "hash" }) do
            it("matches the loaded plugin for the '" .. location .. "' location", function()
                G_reader_settings:saveSetting("document_metadata_folder", location)
                local startup = loadStartupDocSettings()
                local plugin = loadPluginDocSettings()

                for _, book in ipairs(BOOKS) do
                    assert.equals(plugin.getSidecarFilename(book), startup.getSidecarFilename(book))
                    assert.equals(plugin:getSidecarDir(book), startup:getSidecarDir(book))
                    assert.equals(plugin:getSidecarDir(book, location), startup:getSidecarDir(book, location))
                end
                assert.are_not.equal(startup:getSidecarDir(BOOKS[1]), startup:getSidecarDir(BOOKS[2]))
            end)
        end
    end)
end)
