--- Unit tests for KoboKDRM:decryptBook archive entry handling.

describe("KoboKDRM:decryptBook", function()
    local REPLACED_MODULES = {
        "ffi/archiver",
        "src/lib/drm/file_decryptor",
        "src/lib/drm/key_derivation",
        "src/lib/drm/kobo_kdrm",
    }
    local KoboKDRM
    local saved_modules = {}
    local entries
    local written_paths

    setup(function()
        require("spec/helper")

        for _, name in ipairs(REPLACED_MODULES) do
            saved_modules[name] = package.loaded[name]
        end

        package.loaded["ffi/archiver"] = {
            Reader = {
                new = function()
                    return {
                        open = function()
                            return true
                        end,
                        iterate = function()
                            local index = 0
                            return function()
                                index = index + 1
                                return entries[index]
                            end
                        end,
                        extractToMemory = function(_, index)
                            return entries[index].content
                        end,
                        close = function() end,
                    }
                end,
            },
            Writer = {
                new = function()
                    return {
                        open = function()
                            return true
                        end,
                        addFileFromMemory = function(_, path)
                            table.insert(written_paths, path)
                        end,
                        close = function() end,
                    }
                end,
            },
        }
        package.loaded["src/lib/drm/file_decryptor"] = {
            decryptContentKey = function()
                return "content key"
            end,
        }
        package.loaded["src/lib/drm/key_derivation"] = {
            findWorkingKey = function()
                return "user key", "hash key"
            end,
        }
        package.loaded["src/lib/drm/kobo_kdrm"] = nil
        KoboKDRM = require("src/lib/drm/kobo_kdrm")

        KoboKDRM.getDeviceSerial = function()
            return "serial"
        end
        KoboKDRM.getUserId = function()
            return "user"
        end
        KoboKDRM.getContentKeys = function()
            return { ["encrypted.html"] = "key" }
        end
    end)

    teardown(function()
        for _, name in ipairs(REPLACED_MODULES) do
            package.loaded[name] = saved_modules[name]
        end
    end)

    before_each(function()
        written_paths = {}
    end)

    local function decrypt()
        return KoboKDRM:decryptBook("book", "input", "output", "kobo_dir", "db_path")
    end

    it("does not count a directory entry as a failure", function()
        entries = {
            { index = 1, path = "META-INF/", mode = "directory" },
            { index = 2, path = "mimetype", mode = "file", content = "application/epub+zip" },
        }

        local success, message = decrypt()

        assert.is_true(success)
        assert.is_nil(message)
        assert.same({ "mimetype" }, written_paths)
    end)

    it("counts an unreadable regular file as a failure", function()
        entries = { { index = 1, path = "chapter.html", mode = "file" } }

        local success, message = decrypt()

        assert.is_true(success)
        assert.equals("Decrypted with 1 failures", message)
    end)

    it("counts an unreadable entry as a failure when the reader reports no mode", function()
        entries = { { index = 1, path = "chapter.html" } }

        local success, message = decrypt()

        assert.is_true(success)
        assert.equals("Decrypted with 1 failures", message)
    end)
end)
