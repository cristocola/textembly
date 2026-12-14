// Textembly: a plain-text editor window. FLTK draws the window and edits the
// text; the assembly core in textembly.asm loads and saves the file.
#include <FL/Fl.H>
#include <FL/Fl_Window.H>
#include <FL/Fl_Group.H>
#include <FL/Fl_Box.H>
#include <FL/Fl_Button.H>
#include <FL/Fl_Light_Button.H>
#include <FL/Fl_Input.H>
#include <FL/Fl_Text_Buffer.H>
#include <FL/Fl_Text_Editor.H>
#include <FL/Fl_File_Chooser.H>
#include <FL/filename.H>
#include <FL/fl_ask.H>
#include <FL/fl_utf8.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <new>
#include <string>
#include <type_traits>

static const char *const version = "0.3.0";

struct FileData { const char *data; size_t size; };
extern "C" int core_open(const char *);
extern "C" FileData core_data();
extern "C" int core_crlf();
extern "C" int core_is_new();
extern "C" const char *core_save(const char *, size_t);

// Files up to this size open with long lines wrapped. While wrapping, FLTK
// re-measures the whole text on every keystroke (about 4 ms per MiB), so
// bigger files open unwrapped; the Wrap button still turns it on.
static const size_t wrap_limit = 4 << 20;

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

class EditorWindow : public Fl_Window {
    static const int bar = 36;  // toolbar height
    Fl_Text_Buffer document;
    Fl_Button *save_button;
    Fl_Input *find_box;
    Fl_Light_Button *wrap_button;
    Fl_Text_Editor *editor;
    std::string file_name, title;
    bool modified = false;
    bool crlf = false;

    // A toolbar button sized to its label, placed at x; x moves past it.
    template <class Button>
    Button *add_button(int &x, const char *label, int shortcut, Fl_Callback *action) {
        auto *button = new Button(x, 5, 0, 26, label);
        int width = 0, height = 0;
        button->measure_label(width, height);
        button->size(width + (std::is_same<Button, Fl_Light_Button>::value ? 40 : 20), 26);
        button->shortcut(shortcut);
        button->clear_visible_focus();  // clicking keeps the cursor in the text
        button->callback(action, this);
        x += button->w() + 6;
        return button;
    }

    void update_title() {
        title = file_name + (modified ? " (unsaved)" : "") + " — Textembly";
        copy_label(title.c_str());
        if (modified || core_is_new()) save_button->activate();
        else save_button->deactivate();
    }
    static void changed(int, int inserted, int deleted, int, const char *, void *arg) {
        if (inserted || deleted) {
            auto *self = static_cast<EditorWindow *>(arg);
            if (!self->modified) { self->modified = true; self->update_title(); }
        }
    }
    static void save_clicked(Fl_Widget *, void *arg) { static_cast<EditorWindow *>(arg)->save(); }
    static void find_clicked(Fl_Widget *, void *arg) { static_cast<EditorWindow *>(arg)->find(); }
    static void next_clicked(Fl_Widget *, void *arg) { static_cast<EditorWindow *>(arg)->find_next(); }
    static void quit_clicked(Fl_Widget *, void *arg) { static_cast<EditorWindow *>(arg)->close(); }
    static void wrap_clicked(Fl_Widget *, void *arg) {
        auto *self = static_cast<EditorWindow *>(arg);
        self->set_wrap(self->wrap_button->value());
    }
    static void find_typed(Fl_Widget *, void *arg) {
        auto *self = static_cast<EditorWindow *>(arg);
        if (Fl::callback_reason() == FL_REASON_ENTER_KEY) self->find_next();
        else self->show_found(true);
    }

    void show_found(bool found) {
        find_box->color(found ? FL_BACKGROUND2_COLOR : fl_rgb_color(255, 214, 214));
        find_box->redraw();
    }
    void set_wrap(bool on) {
        editor->wrap_mode(on ? Fl_Text_Display::WRAP_AT_BOUNDS : Fl_Text_Display::WRAP_NONE, 0);
        wrap_button->value(on);
        editor->show_insert_position();
    }

public:
    explicit EditorWindow(const char *path)
        : Fl_Window(820, 560), file_name(fl_filename_name(path)) {
        auto *toolbar = new Fl_Group(0, 0, w(), bar);
        int x = 6;
        save_button = add_button<Fl_Button>(x, "Save  Ctrl+S", FL_CTRL + 's', save_clicked);
        add_button<Fl_Button>(x, "Find  Ctrl+F", FL_CTRL + 'f', find_clicked);
        find_box = new Fl_Input(x, 5, 180, 26);
        find_box->when(FL_WHEN_ENTER_KEY_ALWAYS | FL_WHEN_CHANGED);
        find_box->callback(find_typed, this);
        x += find_box->w() + 6;
        add_button<Fl_Button>(x, "Next  F3", FL_F + 3, next_clicked);
        wrap_button = add_button<Fl_Light_Button>(x, "Wrap  Alt+Z", FL_ALT + 'z', wrap_clicked);
        int quit_x = 0;
        auto *quit = add_button<Fl_Button>(quit_x, "Quit  Ctrl+Q", FL_CTRL + 'q', quit_clicked);
        quit->position(w() - 6 - quit->w(), 5);
        toolbar->resizable(new Fl_Box(x, 0, quit->x() - x, bar));  // the stretch between
        toolbar->end();
        editor = new Fl_Text_Editor(0, bar, w(), h() - bar);
        editor->buffer(&document);
        editor->textfont(FL_COURIER);
        editor->textsize(16);
        callback(quit_clicked, this);
        resizable(editor);
        size_range(x + quit->w() + 6, bar + 100);
        end();
    }

    bool load() {
        const FileData file = core_data();
        if (!valid_utf8(file.data, file.size)) {
            fl_alert("This file is not valid UTF-8. Textembly edits UTF-8 and ASCII text only.");
            return false;
        }
        crlf = core_crlf();
        std::string contents;
        contents.reserve(file.size);
        for (size_t i = 0; i < file.size; ++i) {
            if (file.data[i] == '\r') {
                if (i + 1 == file.size || file.data[i + 1] != '\n' || !crlf) {
                    fl_alert("This file mixes line endings. Textembly keeps either LF or CRLF, not both.");
                    return false;
                }
                continue;
            }
            if (file.data[i] == '\n' && crlf && (i == 0 || file.data[i - 1] != '\r')) {
                fl_alert("This file mixes line endings. Textembly keeps either LF or CRLF, not both.");
                return false;
            }
            contents.push_back(file.data[i]);
        }
        document.text(contents.c_str());
        // After the text is in: wrapping an empty editor first would make
        // FLTK measure every character at a width of zero.
        set_wrap(contents.size() <= wrap_limit);
        document.add_modify_callback(changed, this);
        editor->insert_position(0);
        update_title();
        return true;
    }

    bool save() {
        if (!modified && !core_is_new()) return true;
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
        const char *error = core_save(bytes.data(), bytes.size());
        if (error) { fl_alert("%s", error); return false; }
        modified = false;
        update_title();
        return true;
    }

    // Ctrl+F or the Find button: go to the find box, its old text selected.
    void find() {
        find_box->take_focus();
        find_box->insert_position(0, find_box->size());
    }

    // Next, F3 or Enter in the find box: select the next match, ignoring case
    // and starting over from the top after the last one.
    void find_next() {
        const char *needle = find_box->value();
        if (!*needle) { find(); return; }
        int found;
        if (!document.search_forward(editor->insert_position(), needle, &found) &&
            !document.search_forward(0, needle, &found)) {
            show_found(false);
            fl_beep();
            return;
        }
        // Count characters, not bytes: a match may differ in case and length.
        int end = found;
        for (const char *p = needle; *p; p += fl_utf8len1(*p)) end = document.next_char(end);
        document.select(found, end);
        editor->insert_position(end);
        editor->show_insert_position();
        show_found(true);
    }

    void close() {
        if (modified) {
            int choice = fl_choice("Save changes before closing?", "Cancel", "Discard", "Save");
            if (choice == 0 || (choice == 2 && !save())) return;
        }
        hide();
    }

    // Escape returns to the text and never closes the window.
    int handle(int event) override {
        if (event == FL_SHORTCUT && Fl::event_key() == FL_Escape &&
            !Fl::event_state(FL_SHIFT | FL_CTRL | FL_ALT | FL_META)) {
            editor->take_focus();
            return 1;
        }
        return Fl_Window::handle(event);
    }

    void focus_text() { editor->take_focus(); }
};

int main(int argc, char **argv) {
    if (argc == 2 && std::strcmp(argv[1], "--help") == 0) {
        std::puts("Usage: textembly [--] [FILE]");
        return 0;
    }
    if (argc == 2 && std::strcmp(argv[1], "--version") == 0) {
        std::printf("textembly %s\n", version);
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
    else { std::fputs("Usage: textembly [--] [FILE]\n", stderr); return 1; }
    if (!path) return argc == 1 ? 0 : 1;
    int result = core_open(path);
    if (result != 0) {
        fl_alert(result == 2 ? "Textembly opens regular text files up to 64 MiB, without NUL bytes."
                             : "Could not open or read this file.");
        return 1;
    }
    EditorWindow window(path);
    if (!window.load()) return 1;
    window.show();
    window.focus_text();
    return Fl::run();
}
