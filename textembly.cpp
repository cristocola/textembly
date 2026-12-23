// Textembly: a plain text editor window. FLTK draws the window and edits the
// text; the assembly core in textembly.asm loads, checks and saves the file.
#include <FL/Fl.H>
#include <FL/Fl_Window.H>
#include <FL/Fl_Group.H>
#include <FL/Fl_Box.H>
#include <FL/Fl_Button.H>
#include <FL/Fl_Light_Button.H>
#include <FL/Fl_Input.H>
#include <FL/Fl_Menu_Item.H>
#include <FL/Fl_Text_Buffer.H>
#include <FL/Fl_Text_Editor.H>
#include <FL/Fl_File_Chooser.H>
#include <FL/filename.H>
#include <FL/fl_ask.H>
#include <FL/fl_utf8.h>
#include <fcntl.h>
#include <sys/inotify.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <algorithm>
#include <cerrno>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <initializer_list>
#include <new>
#include <string>
#include <type_traits>

static const char *const version = "0.5.0";

// The core. textembly.asm says what each call does and returns.
struct Bytes { char *data; size_t size; };
enum { opened, open_failed, not_text, not_utf8 };             // core_open
enum { lf, crlf, mixed };                                     // core_endings
enum { saved, save_failed, changed_on_disk, hard_links, too_large };  // core_save
extern "C" int core_open(const char *);
extern "C" Bytes core_data();
extern "C" int core_endings();
extern "C" int core_is_new();
extern "C" const char *core_path();
extern "C" Bytes core_state();
extern "C" int core_unchanged();
extern "C" int core_save(const char *, size_t);

// Files up to this size open with long lines wrapped. While wrapping, FLTK
// re-measures the whole text on every keystroke (about 4 ms per MiB), so
// bigger files open unwrapped; the Wrap button still turns it on.
static const size_t wrap_limit = 4 << 20;

// The pieces as one string, in one place: a chain of + makes far more code.
__attribute__((noinline)) static std::string join(std::initializer_list<const char *> pieces) {
    std::string out;
    for (const char *piece : pieces) out += piece;
    return out;
}

static std::string folder_of(const char *path) {
    const char *slash = std::strrchr(path, '/');
    return slash ? std::string(path, slash + 1) : "./";
}

// The file's name for a message. FLTK reads a single @ there as a symbol.
static std::string name_of(const char *path) {
    std::string name;
    for (const char *p = fl_filename_name(path); *p; ++p) name.append(*p == '@' ? 2 : 1, *p);
    return name;
}

// Opens a file in the core. Returns what to tell the user when it cannot be
// shown, else an empty string.
static std::string open_problem(const char *path, int &result) {
    errno = 0;
    result = core_open(path);
    const std::string name = name_of(path);
    if (result == not_text) return join({name.c_str(), " is not a text file, or it is larger than 64 MiB."});
    if (result == open_failed) {
        const char *why = errno == 0 ? "another program is changing it right now" :
                          errno == ELOOP ? "it is a link to a file that does not exist" : std::strerror(errno);
        return join({"Could not open ", name.c_str(), ": ", why, "."});
    }
    const std::string folder = folder_of(path);
    if (core_is_new() && access(folder.c_str(), W_OK) != 0)
        return join({"Could not create ", name.c_str(), " in ", folder.c_str(), ": ", std::strerror(errno), "."});
    return "";
}

// The text with every line break (LF, CR LF or a lone CR) written as `end`.
static std::string with_line_ends(const char *text, size_t size, const char *end) {
    std::string out;
    out.reserve(size);
    for (size_t i = 0; i < size; ++i) {
        if (text[i] == '\r' && i + 1 < size && text[i + 1] == '\n') continue;
        if (text[i] == '\r' || text[i] == '\n') out += end;
        else out.push_back(text[i]);
    }
    return out;
}

// Text that is not UTF-8, readable: FLTK takes the stray bytes for Windows-1252.
static std::string as_utf8(const std::string &text) {
    std::string out;
    out.reserve(text.size() + text.size() / 8);
    const char *end = text.data() + text.size();
    for (const char *p = text.data(); p < end;) {
        int length = 1;
        char character[5];
        const unsigned code = fl_utf8decode(p, end, &length);
        out.append(character, fl_utf8encode(code, character));
        p += length;
    }
    return out;
}

// The text area. While locked it scrolls, selects and copies but takes no edits.
struct TextArea : Fl_Text_Editor {
    bool locked = false;
    using Fl_Text_Editor::Fl_Text_Editor;
    int handle(int event) override {
        // FLTK's right click menu first drops the selection when the click is past
        // the end of a line or below the text, and Copy would then copy nothing.
        // With text selected, show the same menu and keep the selection.
        if (event == FL_PUSH && Fl::event_button() == FL_RIGHT_MOUSE && buffer()->selected() &&
            Fl::event_inside(text_area.x, text_area.y, text_area.w, text_area.h)) {
            selection_menu();
            return 1;
        }
        return locked ? Fl_Text_Display::handle(event) : Fl_Text_Editor::handle(event);
    }
    void selection_menu() {
        Fl_Menu_Item items[4] = {};
        items[0].text = Fl_Input::cut_menu_text;
        items[1].text = Fl_Input::copy_menu_text;
        items[2].text = Fl_Input::paste_menu_text;
        if (locked) items[0].flags = items[2].flags = FL_MENU_INACTIVE;
        take_focus();
        window()->cursor(FL_CURSOR_DEFAULT);
        const Fl_Menu_Item *picked = items->popup(Fl::event_x(), Fl::event_y());
        if (picked == &items[0]) kf_cut(0, this);
        else if (picked == &items[1]) kf_copy(0, this);
        else if (picked == &items[2]) kf_paste(0, this);
    }
    int top_line() const { return mTopLineNum; }
    int left_edge() const { return mHorizOffset; }
};

class EditorWindow : public Fl_Window {
    static const int bar = 36;  // toolbar height
    Fl_Text_Buffer document;
    Fl_Button *save_button;
    Fl_Input *find_box;
    Fl_Light_Button *wrap_button, *dark_button;
    TextArea *editor;
    const char *locked_why = "";
    int endings = lf;
    int watcher = -1;           // inotify on the file's folder
    bool untitled = false;      // a new text: the first save asks for its name
    bool modified = false;
    bool stale = false;         // the file on disk is newer than the text shown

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

    static EditorWindow *self(void *arg) { return static_cast<EditorWindow *>(arg); }
    static void changed(int, int inserted, int deleted, int, const char *, void *arg) {
        if ((inserted || deleted) && !self(arg)->modified) {
            self(arg)->modified = true;
            self(arg)->update_title();
        }
    }
    static void save_clicked(Fl_Widget *, void *arg) { self(arg)->save(); }
    static void find_clicked(Fl_Widget *, void *arg) { self(arg)->find(); }
    static void next_clicked(Fl_Widget *, void *arg) { self(arg)->find_next(); }
    static void quit_clicked(Fl_Widget *, void *arg) { self(arg)->close(); }
    static void wrap_clicked(Fl_Widget *, void *arg) { self(arg)->set_wrap(self(arg)->wrap_button->value()); }
    static void dark_clicked(Fl_Widget *, void *arg) {
        self(arg)->set_dark(self(arg)->dark_button->value());
        remember_dark(self(arg)->dark_button->value());
    }
    static void find_typed(Fl_Widget *, void *arg) {
        if (Fl::callback_reason() == FL_REASON_ENTER_KEY) self(arg)->find_next();
        else self(arg)->show_found(true);
    }

    void update_title() {
        const char *note = modified ? "unsaved" : locked_why;
        const char *also = !stale ? "" : *note ? ", changed on disk" : "changed on disk";
        const bool any = *note || *also;
        copy_label(join({untitled ? "Untitled" : fl_filename_name(core_path()), any ? " (" : "", note, also, any ? ")" : "",
                         " — Textembly"}).c_str());
        if (modified || untitled || core_is_new()) save_button->activate();
        else save_button->deactivate();
    }
    void show_found(bool found) {
        find_box->color(found ? FL_BACKGROUND2_COLOR :
                        dark_button->value() ? fl_rgb_color(110, 44, 44) : fl_rgb_color(255, 214, 214));
        find_box->redraw();
    }
    void set_wrap(bool on) {
        editor->wrap_mode(on ? Fl_Text_Display::WRAP_AT_BOUNDS : Fl_Text_Display::WRAP_NONE, 0);
        wrap_button->value(on);
        editor->show_insert_position();
    }

    // The Dark button is remembered by an empty file. Nothing else is stored.
    static std::string settings(const char *name) {
        const char *config = std::getenv("XDG_CONFIG_HOME"), *home = std::getenv("HOME");
        return config && *config ? join({config, name}) : join({home ? home : "", "/.config", name});
    }
    static void remember_dark(bool on) {
        const std::string file = settings("/textembly/dark");
        if (!on) { unlink(file.c_str()); return; }
        mkdir(settings("").c_str(), 0700);
        mkdir(settings("/textembly").c_str(), 0755);
        const int made = open(file.c_str(), O_WRONLY | O_CREAT | O_CLOEXEC, 0644);
        if (made >= 0) ::close(made);
    }
    void set_dark(bool on) {
        dark_button->value(on);
        if (on) {
            Fl::background(52, 55, 60);
            Fl::background2(30, 32, 35);
            Fl::foreground(222, 224, 227);
            Fl::set_color(FL_SELECTION_COLOR, 56, 92, 148);
        } else {
            Fl::background(192, 192, 192);
            Fl::background2(255, 255, 255);
            Fl::foreground(0, 0, 0);
            Fl::set_color(FL_SELECTION_COLOR, 0, 0, 128);
        }
        show_found(true);
        Fl::redraw();
    }

    // Shows what the core has loaded.
    void show_text(bool utf8) {
        const Bytes file = core_data();
        const int position = editor->insert_position();
        const int top = editor->top_line(), left = editor->left_edge();
        endings = core_endings();
        if (utf8 && endings == lf) document.text(file.data);
        else {
            const std::string text = with_line_ends(file.data, file.size, "\n");
            document.text(utf8 ? text.c_str() : as_utf8(text).c_str());
        }
        madvise(file.data, file.size, MADV_DONTNEED);  // FLTK has its own copy now
        locked_why = !utf8 ? "read-only: not UTF-8" :
                     !core_is_new() && (access(core_path(), W_OK) != 0 ||
                                        access(folder_of(core_path()).c_str(), W_OK) != 0) ? "read-only" : "";
        editor->locked = *locked_why;
        editor->insert_position(document.utf8_align(std::min(position, document.length())));
        if (top > 1 || left > 0) editor->scroll(top, left);
        modified = stale = false;
        update_title();
    }

    // Follows the file's folder, because most programs save by putting a new
    // file in place of the old one. The kernel reports; nothing is polled.
    void watch() {
        if (watcher >= 0) { Fl::remove_fd(watcher); ::close(watcher); }
        watcher = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
        if (watcher < 0) return;
        inotify_add_watch(watcher, folder_of(core_path()).c_str(), IN_CLOSE_WRITE | IN_MOVED_TO);
        Fl::add_fd(watcher, FL_READ, folder_changed, this);
    }
    static void folder_changed(int watcher, void *arg) {
        alignas(inotify_event) char events[4096];
        const char *name = fl_filename_name(core_path());
        bool ours = false;
        ssize_t size;
        while ((size = read(watcher, events, sizeof events)) > 0)
            for (char *at = events; at < events + size;) {
                auto *event = reinterpret_cast<inotify_event *>(at);
                if (event->len && std::strcmp(event->name, name) == 0) ours = true;
                at += sizeof *event + event->len;
            }
        // Many writes in a row, as to a log, make one refresh.
        if (ours && !Fl::has_timeout(file_changed, arg)) Fl::add_timeout(0.1, file_changed, arg);
    }
    static void file_changed(void *arg) { self(arg)->refresh(); }

    // The file changed on disk: show it, unless that would lose edits.
    void refresh() {
        if (Fl::modal()) { Fl::repeat_timeout(0.5, file_changed, this); return; }
        const bool newer = core_is_new() ? access(core_path(), F_OK) == 0 : !core_unchanged();
        if (!newer) return;
        if (!modified) {
            const std::string path = core_path();
            const int result = core_open(path.c_str());
            if ((result == opened && !core_is_new()) || result == not_utf8) {
                show_text(result == opened);
                return;
            }  // else the core refuses a plain save, and the text shown stays
        }
        stale = true;
        update_title();
    }

    // Trying another file must not make the core forget the open one.
    static std::string remember_file() {
        const Bytes state = core_state();
        return std::string(state.data, state.size);
    }
    static void return_to_file(const std::string &before) {
        std::memcpy(core_state().data, before.data(), before.size());
    }

    static std::string save_problem(int result) {
        const std::string name = name_of(core_path());
        switch (result) {
        case saved: return "";
        case changed_on_disk: return join({name.c_str(), " has changed on disk since you opened it."});
        case hard_links: return join({name.c_str(), " has several names (hard links), and saving would separate them."});
        case too_large: return "Textembly saves up to 64 MiB.";
        default: return join({"Could not save ", name.c_str(), ": ",
                              errno ? std::strerror(errno) : "the path is too long", "."});
        }
    }

    // notes.txt becomes notes-copy.txt, the name offered for a copy.
    static std::string copy_path() {
        std::string path = core_path();
        return path.insert(fl_filename_ext(path.c_str()) - path.c_str(), "-copy");
    }

    // Ask where to save. False when the user cancels.
    static bool pick(const char *title, const std::string &offer, std::string &name) {
        const char *path = fl_file_chooser(title, "*", offer.c_str());
        if (path) name = path;
        return path;
    }
    static bool pick_name(std::string &name) { return pick("Save as", std::string(name), name); }
    static bool pick_copy(std::string &name) { return pick("Save a copy", copy_path(), name); }

    // Saves to a path other than the open file, or over a version on disk that
    // is not the one shown. The core keeps the new file only when that worked.
    std::string save_to(const std::string &path, const std::string &text, bool ask) {
        const std::string before = remember_file();
        int result;
        std::string problem = open_problem(path.c_str(), result);
        if (result == not_utf8)
            problem = join({name_of(core_path()).c_str(), " on disk is not UTF-8 text, so it stays as it is."});
        // Without a middle button Enter answers nothing, so a key held too long
        // on the way here cannot replace a file.
        if (problem.empty() && ask && !core_is_new() &&
            fl_choice("%s already exists.", "Cancel", nullptr, "Replace it", name_of(core_path()).c_str()) != 2)
            problem = "Nothing was saved.";
        if (problem.empty()) {
            errno = 0;
            problem = save_problem(core_save(text.data(), text.size()));
        }
        if (!problem.empty()) return_to_file(before);
        return problem;
    }

public:
    EditorWindow() : Fl_Window(900, 560) {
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
        dark_button = add_button<Fl_Light_Button>(x, "Dark  Alt+D", FL_ALT + 'd', dark_clicked);
        int quit_x = 0;
        auto *quit = add_button<Fl_Button>(quit_x, "Quit  Ctrl+Q", FL_CTRL + 'q', quit_clicked);
        quit->position(w() - 6 - quit->w(), 5);
        toolbar->resizable(new Fl_Box(x, 0, quit->x() - x, bar));  // the stretch between
        toolbar->end();
        editor = new TextArea(0, bar, w(), h() - bar);
        editor->buffer(&document);
        editor->textfont(FL_COURIER);
        editor->textsize(16);
        // Ctrl+Shift+C and V too, as in a terminal.
        editor->add_key_binding('c', FL_CTRL | FL_SHIFT, Fl_Text_Editor::kf_copy);
        editor->add_key_binding('v', FL_CTRL | FL_SHIFT, Fl_Text_Editor::kf_paste);
        document.add_modify_callback(changed, this);
        callback(quit_clicked, this);
        resizable(editor);
        size_range(x + quit->w() + 6, bar + 100);
        end();
        if (access(settings("/textembly/dark").c_str(), F_OK) == 0) set_dark(true);
    }

    // An empty page, ready to write.
    void start_empty() {
        untitled = true;
        update_title();
        set_wrap(true);
        editor->take_focus();
    }

    // The file the core has just opened.
    void start(bool utf8) {
        show_text(utf8);
        // After the text is in: wrapping an empty editor first would make
        // FLTK measure every character at a width of zero.
        set_wrap(static_cast<size_t>(document.length()) <= wrap_limit);
        editor->take_focus();
        watch();
    }

    bool save() {
        if (editor->locked || (!modified && !untitled && !core_is_new())) return true;
        if (endings == mixed) {
            const int choice = fl_choice("%s mixes two kinds of line endings.\nSave all lines with which one?",
                                         "Cancel", "LF (Linux)", "CRLF (Windows)", name_of(core_path()).c_str());
            if (choice == 0) return false;
            endings = choice == 1 ? lf : crlf;
        }
        std::string text;
        try {
            char *raw = document.text();
            if (!raw) throw std::bad_alloc();
            const size_t size = std::strlen(raw);
            try {
                if (endings == lf && !std::memchr(raw, '\r', size)) text.assign(raw, size);
                else text = with_line_ends(raw, size, endings == crlf ? "\r\n" : "\n");
            } catch (...) { std::free(raw); throw; }
            std::free(raw);
        } catch (const std::bad_alloc &) {
            fl_alert("Not enough memory to save. Your edits remain open.");
            return false;
        }
        int result = saved;
        std::string problem, name;  // the name picked last for a new text
        if (untitled) {
            if (!pick_name(name)) return false;
            problem = save_to(name, text, true);
        } else {
            errno = 0;
            result = core_save(text.data(), text.size());
            problem = save_problem(result);
            if (result == too_large) { fl_alert("%s", problem.c_str()); return false; }
        }
        const bool moved = untitled || !problem.empty();
        while (!problem.empty()) {
            const int choice = fl_choice("%s\nYour text is still open.", "Cancel",
                                         untitled ? "Choose another name..." : "Save a copy...",
                                         result == changed_on_disk ? "Overwrite" : nullptr, problem.c_str());
            if (choice == 0) return false;
            if (choice == 2) problem = save_to(std::string(core_path()), text, false);
            else if (untitled ? pick_name(name) : pick_copy(name)) problem = save_to(name, text, true);
        }
        untitled = false;
        if (moved) watch();
        modified = stale = false;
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
        if (modified && !(untitled && document.length() == 0)) {
            // Enter presses the middle one, so it must be the one that loses nothing.
            const int choice = fl_choice("%s has unsaved changes.\nSave them before closing?", "Cancel", "Save", "Discard",
                                         untitled ? "This text" : name_of(core_path()).c_str());
            if (choice == 0 || (choice == 1 && !save())) return;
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
};

int main(int argc, char **argv) {
    if (argc == 2 && std::strcmp(argv[1], "--version") == 0) {
        std::printf("textembly %s\n", version);
        return 0;
    }
    // The menu entry runs "textembly -- FILE", or "textembly --" without a file.
    const bool dashes = argc > 1 && std::strcmp(argv[1], "--") == 0;
    const int files = argc - 1 - dashes;
    const char *path = files == 1 ? argv[argc - 1] : nullptr;
    if (files > 1 || (path && !dashes && path[0] == '-')) {
        const bool help = path && std::strcmp(path, "--help") == 0;
        std::fputs("Usage: textembly [--] [FILE]\n", help ? stdout : stderr);
        return help ? 0 : 1;
    }
    // A program that pastes may stop reading early. FLTK is still writing then,
    // and SIGPIPE would end Textembly and lose the edits.
    std::signal(SIGPIPE, SIG_IGN);
    // FLTK's Wayland title bars come from libdecor, whose plugin loads GTK.
    // KDE draws title bars itself, so keep that plugin out of the process.
    const char *desktop = std::getenv("XDG_CURRENT_DESKTOP");
    if (desktop && std::strstr(desktop, "KDE"))
        setenv("LIBDECOR_PLUGIN_DIR", "/nonexistent", 1);
    Fl_Window::default_xclass("textembly");  // the name of the menu entry
    fl_message_title_default("Textembly");
    int result = opened;
    if (path) {
        const std::string problem = open_problem(path, result);
        if (!problem.empty()) {
            fl_alert("%s", problem.c_str());
            return 1;
        }
    }
    EditorWindow window;
    if (path) window.start(result != not_utf8);
    else window.start_empty();
    window.show();
    return Fl::run();
}
