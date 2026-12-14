// Textembly's native window. The document is loaded and saved by the assembly
// core; FLTK provides the window, UTF-8 text editing, selection and clipboard.
#include <FL/Fl.H>
#include <FL/Fl_Window.H>
#include <FL/Fl_Text_Buffer.H>
#include <FL/Fl_Text_Editor.H>
#include <FL/Fl_Button.H>
#include <FL/Fl_File_Chooser.H>
#include <FL/filename.H>
#include <FL/fl_ask.H>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>

struct FileData { const char *data; size_t size; };
extern "C" int window_file_open(const char *);
extern "C" FileData window_file_data();
extern "C" int window_file_crlf();
extern "C" int window_file_is_new();
extern "C" const char *window_file_save(const char *, size_t);

// Strict UTF-8: no overlong forms, surrogates or code points above U+10FFFF.
static bool valid_utf8(const char *text, size_t size) {
    const auto *s = reinterpret_cast<const unsigned char *>(text);
    size_t i = 0;
    while (i < size) {
        unsigned char c = s[i];
        if (c < 0x80) { ++i; continue; }
        size_t length;
        unsigned char low = 0x80, high = 0xbf;  // range of the second byte
        if (c >= 0xc2 && c <= 0xdf) length = 2;
        else if (c >= 0xe0 && c <= 0xef) {
            length = 3;
            if (c == 0xe0) low = 0xa0;
            if (c == 0xed) high = 0x9f;
        } else if (c >= 0xf0 && c <= 0xf4) {
            length = 4;
            if (c == 0xf0) low = 0x90;
            if (c == 0xf4) high = 0x8f;
        } else return false;
        if (size - i < length || s[i + 1] < low || s[i + 1] > high) return false;
        for (size_t k = 2; k < length; ++k)
            if ((s[i + k] & 0xc0) != 0x80) return false;
        i += length;
    }
    return true;
}

class EditorWindow;
class TextView : public Fl_Text_Editor {
public:
    EditorWindow *owner = nullptr;
    TextView(int x, int y, int w, int h) : Fl_Text_Editor(x, y, w, h) {}
    int handle(int event) override;
};

class EditorWindow : public Fl_Window {
    Fl_Text_Buffer document;
    TextView editor;
    Fl_Button save_button;
    std::string file_name;
    bool modified = false;
    bool crlf = false;
    std::string title;
    static constexpr size_t wrap_limit = 2 << 20;  // 2 MiB, see load()

    void update_title() {
        title = file_name + (modified ? " (unsaved)" : "") + " — Textembly";
        copy_label(title.c_str());
        if (modified || window_file_is_new()) save_button.activate();
        else save_button.deactivate();
    }
    static void changed(int, int inserted, int deleted, int, const char *, void *arg) {
        if (inserted || deleted) {
            auto *self = static_cast<EditorWindow *>(arg);
            self->modified = true;
            self->update_title();
        }
    }
    static void save_clicked(Fl_Widget *, void *arg) {
        static_cast<EditorWindow *>(arg)->save();
    }
    static void close_clicked(Fl_Widget *, void *arg) {
        if (Fl::event() == FL_SHORTCUT && Fl::event_key() == FL_Escape) return;
        static_cast<EditorWindow *>(arg)->close();
    }
public:
    explicit EditorWindow(const char *path)
        : Fl_Window(820, 560), editor(0, 44, 820, 516), save_button(10, 8, 70, 28, "Save"),
          file_name(fl_filename_name(path)) {
        begin();
        editor.buffer(&document);
        editor.textfont(FL_COURIER);
        editor.textsize(16);
        editor.owner = this;
        save_button.callback(save_clicked, this);
        callback(close_clicked, this);
        resizable(editor);
        end();
    }
    bool load() {
        const FileData file = window_file_data();
        if (!valid_utf8(file.data, file.size)) {
            fl_alert("This file is not valid UTF-8. Use the terminal edition for its original bytes.");
            return false;
        }
        crlf = window_file_crlf();
        std::string contents;
        contents.reserve(file.size);
        for (size_t i = 0; i < file.size; ++i) {
            if (file.data[i] == '\r') {
                if (i + 1 == file.size || file.data[i + 1] != '\n' || !crlf) {
                    fl_alert("This file has mixed or unsupported line endings. Use the terminal edition to preserve it.");
                    return false;
                }
                continue;
            }
            if (file.data[i] == '\n' && crlf && (i == 0 || file.data[i - 1] != '\r')) {
                fl_alert("This file has mixed line endings. Use the terminal edition to preserve it.");
                return false;
            }
            contents.push_back(file.data[i]);
        }
        document.text(contents.c_str());
        // Wrap long lines at the window's edge; only the display changes, never
        // the saved bytes. Switched on after the text is in: on before, FLTK
        // measures every character while the editor has no width yet. Wrapping
        // costs FLTK a pass over the file on each edit and scroll, so bigger
        // files stay unwrapped and typing in them stays instant.
        if (contents.size() <= wrap_limit)
            editor.wrap_mode(Fl_Text_Display::WRAP_AT_BOUNDS, 0);
        document.add_modify_callback(changed, this);
        editor.insert_position(0);
        update_title();
        return true;
    }
    bool save() {
        if (!modified && !window_file_is_new()) return true;
        char *raw = document.text();
        if (!raw) { fl_alert("Could not prepare the text for saving."); return false; }
        std::string bytes;
        try {
            size_t length = std::strlen(raw);
            bytes.reserve(length);
            for (size_t i = 0; i < length; ++i) {
                if (raw[i] == '\r') {
                    if (i + 1 < length && raw[i + 1] == '\n') continue;
                    std::free(raw);
                    fl_alert("A pasted carriage return cannot be saved safely. Remove it and try again.");
                    return false;
                }
                if (raw[i] == '\n' && crlf) bytes.push_back('\r');
                bytes.push_back(raw[i]);
            }
        } catch (const std::bad_alloc &) {
            std::free(raw);
            fl_alert("Not enough memory to save. Your edits remain open.");
            return false;
        }
        std::free(raw);
        const char *error = window_file_save(bytes.data(), bytes.size());
        if (error) { fl_alert("%s", error); return false; }
        modified = false;
        update_title();
        return true;
    }
    void close() {
        if (modified) {
            int choice = fl_choice("Save changes before closing?", "Cancel", "Discard", "Save");
            if (choice == 0 || (choice == 2 && !save())) return;
        }
        hide();
    }
};

int TextView::handle(int event) {
    if (event == FL_SHORTCUT || event == FL_KEYDOWN) {
        int mods = Fl::event_state() & (FL_CTRL | FL_ALT | FL_META | FL_SHIFT);
        if (mods == FL_CTRL && Fl::event_key() == 's') { owner->save(); return 1; }
        if (mods == FL_CTRL && Fl::event_key() == 'q') { owner->close(); return 1; }
    }
    return Fl_Text_Editor::handle(event);
}

int main(int argc, char **argv) {
    if (argc == 2 && std::strcmp(argv[1], "--help") == 0) {
        std::puts("Usage: textembly-window [--] FILE");
        return 0;
    }
    // FLTK's Wayland title bars come from libdecor, whose plugin loads GTK.
    // KDE draws title bars itself, so keep that plugin out of the process.
    const char *desktop = std::getenv("XDG_CURRENT_DESKTOP");
    if (desktop && std::strstr(desktop, "KDE"))
        setenv("LIBDECOR_PLUGIN_DIR", "/nonexistent", 1);
    const char *path = nullptr;
    if (argc == 2) path = argv[1];
    else if (argc == 3 && std::strcmp(argv[1], "--") == 0) path = argv[2];
    else if (argc == 1) path = fl_file_chooser("Open a text file", "*", "");
    else { std::fputs("Usage: textembly-window [--] FILE\n", stderr); return 1; }
    if (!path) return argc == 1 ? 0 : 1;
    int result = window_file_open(path);
    if (result != 0) {
        fl_alert(result == 2 ? "Open a regular text file with no NUL bytes, up to 64 MiB." : "Could not open or read this file.");
        return 1;
    }
    EditorWindow window(path);
    if (!window.load()) return 1;
    window.show();
    window.take_focus();
    return Fl::run();
}
