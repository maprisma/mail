#include "my_application.h"

#include "desktop_session.h"

#include <flutter_linux/flutter_linux.h>

#include "flutter/generated_plugin_registrant.h"

// Maprisma Mail's window: one instance (com.maprisma.Mail; a second start shows the first
// window), a header bar titled "Maprisma Mail", and the "maprisma-mail/window" channel:
// "titlebar" (dark or light, as the desktop's palette) and, to Dart, "open" with a second
// start's words (`--compose`, `--page settings`, `mailto:` later; the window comes up) and
// "check" (a second start's `--check`, the bar icon's "Check for mail": the window stays as it
// is, shown or hidden). `--toggle` (the bar icon, Maprisma Shell, the Launcher)
// hides the window when it is shown (in front or not) and shows it otherwise. Dart calls
// "hide" (Esc on the main page), "size" (the saved size), "geometry", "title" (with the unread
// count) and "busy": while mail waits in the outbox, the close button hides the window instead
// of quitting (rule 6: closing never drops a send), so the backend can deliver it. "guard"
// (a message is being written): the close button only sends "close-request" to Dart, which
// asks before discarding an edited draft and then calls "close" (hide while busy, else quit).
// A second start's command (--toggle, words, --check) that comes before Dart says "ready" (its
// accounts are loaded) waits in a queue and runs then, so none is lost or runs too early; 20 s
// after the first frame the queue runs anyway (a Dart that never says it).

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  FlMethodChannel* window_channel;
  gboolean busy;
  gboolean guard;
  // Settings › Keep checking for mail when the window is closed: the close button hides.
  gboolean keep;
  // --hidden (the bar icon at login): the first start shows no window until it is asked to.
  gboolean start_hidden;
  // A quit was asked for (the 30 s fallback runs once).
  gboolean quitting;
  // Dart said "ready"; until then second-start commands wait in `pending` ((s@as): the action
  // and its words).
  gboolean ready;
  GPtrArray* pending;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// The window, also while hidden (gtk_application_get_active_window skips none of them).
static GtkWindow* main_window(GApplication* application) {
  GList* windows = gtk_application_get_windows(GTK_APPLICATION(application));
  return windows == nullptr ? nullptr : GTK_WINDOW(windows->data);
}

// --- the window's size (Maprisma layout rule 5a) ---------------------------------

// The monitor the window is on, else the largest one (the window is not placed yet).
static GdkMonitor* size_monitor(GtkWindow* window) {
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(window));
  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
  if (gdk_window != nullptr && gtk_widget_get_mapped(GTK_WIDGET(window))) {
    GdkMonitor* at = gdk_display_get_monitor_at_window(display, gdk_window);
    if (at != nullptr) return at;
  }
  GdkMonitor* best = nullptr;
  gint best_area = 0;
  for (gint i = 0; i < gdk_display_get_n_monitors(display); i++) {
    GdkMonitor* monitor = gdk_display_get_monitor(display, i);
    GdkRectangle area;
    gdk_monitor_get_workarea(monitor, &area);
    if (area.width * area.height > best_area) {
      best = monitor;
      best_area = area.width * area.height;
    }
  }
  return best;
}

// "size" [width, height]: the saved size, at most the screen's work area, at least 420 x 320.
static void resize_clamped(GtkWindow* window, gint width, gint height) {
  GdkMonitor* monitor = size_monitor(window);
  if (monitor != nullptr) {
    GdkRectangle area;
    gdk_monitor_get_workarea(monitor, &area);
    if (area.width > 0) width = MIN(width, area.width);
    if (area.height > 0) height = MIN(height, area.height);
  }
  gtk_window_resize(window, MAX(width, 420), MAX(height, 320));
}

// "geometry": {width, height, free}; free = shown and neither maximized, fullscreen nor tiled
// (only a size the user gave it is saved).
static FlValue* window_geometry(GtkWindow* window) {
  gint width = 0, height = 0;
  gtk_window_get_size(window, &width, &height);
  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
  GdkWindowState state = gdk_window != nullptr ? gdk_window_get_state(gdk_window) : (GdkWindowState)0;
  // Hyprland reports every window as maximised and tiled, floating ones too: there only full
  // screen means the size isn't the user's (the maprisma-app rule).
  GdkWindowState busy = (GdkWindowState)(GDK_WINDOW_STATE_FULLSCREEN |
      (maprisma_on_hyprland() ? 0 : (GDK_WINDOW_STATE_MAXIMIZED | GDK_WINDOW_STATE_TILED)));
  gboolean free = gtk_widget_get_visible(GTK_WIDGET(window)) && (state & busy) == 0;
  FlValue* map = fl_value_new_map();
  fl_value_set_string_take(map, "width", fl_value_new_int(width));
  fl_value_set_string_take(map, "height", fl_value_new_int(height));
  fl_value_set_string_take(map, "free", fl_value_new_bool(free));
  return map;
}

static void run_pending(MyApplication* self);
static void request_quit(MyApplication* self);

static void window_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                           gpointer user_data) {
  g_autoptr(FlMethodResponse) response = nullptr;
  const gchar* name = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  if (g_strcmp0(name, "ready") == 0) {
    // Dart has its accounts: the commands that waited run now.
    run_pending(MY_APPLICATION(user_data));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "titlebar") == 0) {
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) {
      g_object_set(gtk_settings_get_default(), "gtk-application-prefer-dark-theme",
                   fl_value_get_bool(args), nullptr);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "hide") == 0) {
    // Esc on the main page: hidden as by --toggle; running jobs go on.
    GtkWindow* window = main_window(g_application_get_default());
    if (window != nullptr) gtk_widget_hide(GTK_WIDGET(window));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "size") == 0) {
    GtkWindow* window = main_window(g_application_get_default());
    if (window != nullptr && args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_LIST &&
        fl_value_get_length(args) == 2 &&
        fl_value_get_type(fl_value_get_list_value(args, 0)) == FL_VALUE_TYPE_INT &&
        fl_value_get_type(fl_value_get_list_value(args, 1)) == FL_VALUE_TYPE_INT) {
      resize_clamped(window, (gint)fl_value_get_int(fl_value_get_list_value(args, 0)),
                     (gint)fl_value_get_int(fl_value_get_list_value(args, 1)));
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "busy") == 0) {
    MyApplication* self = MY_APPLICATION(user_data);
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) self->busy = fl_value_get_bool(args);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "quit-now") == 0) {
    // Dart has sent what waited for Undo: end.
    g_application_quit(G_APPLICATION(user_data));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "quit") == 0) {
    // Ctrl+Q: as Quit Maprisma Mail in the bar icon's menu.
    g_action_group_activate_action(G_ACTION_GROUP(user_data), "quit", nullptr);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "keep") == 0) {
    MyApplication* self = MY_APPLICATION(user_data);
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) self->keep = fl_value_get_bool(args);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "guard") == 0) {
    MyApplication* self = MY_APPLICATION(user_data);
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) self->guard = fl_value_get_bool(args);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "close") == 0) {
    // Dart has dealt with the draft: close as the button does without the guard.
    MyApplication* self = MY_APPLICATION(user_data);
    self->guard = FALSE;
    GtkWindow* window = main_window(g_application_get_default());
    if (window != nullptr) gtk_window_close(window);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "title") == 0) {
    GtkWindow* window = main_window(g_application_get_default());
    if (window != nullptr && args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_STRING) {
      const gchar* title = fl_value_get_string(args);
      gtk_window_set_title(window, title);
      GtkWidget* bar = gtk_window_get_titlebar(window);
      if (bar != nullptr && GTK_IS_HEADER_BAR(bar)) gtk_header_bar_set_title(GTK_HEADER_BAR(bar), title);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(name, "geometry") == 0) {
    GtkWindow* window = main_window(g_application_get_default());
    g_autoptr(FlValue) geometry = window != nullptr ? window_geometry(window) : fl_value_new_null();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(geometry));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

// The close button: while a message is being written Dart decides (it asks before dropping an
// edited draft); while mail waits to be sent the window only hides (the backend sends it);
// otherwise the app ends (after Dart sent the actions waiting for Undo), and with it the backend
// (its stdin closes).
static gboolean delete_event_cb(GtkWidget* widget, GdkEvent* event, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (self->guard && self->window_channel != nullptr) {
    gtk_widget_show(widget);
    gtk_window_present(GTK_WINDOW(widget));
    fl_method_channel_invoke_method(self->window_channel, "close-request", nullptr, nullptr, nullptr, nullptr);
    return TRUE;
  }
  if (self->busy || self->keep) {
    gtk_widget_hide(widget);
    return TRUE;
  }
  // The app ends: Dart first sends the actions that wait for Undo.
  gtk_widget_hide(widget);
  request_quit(self);
  return TRUE;
}

static gboolean ready_fallback_cb(gpointer user_data) {
  run_pending(MY_APPLICATION(user_data));
  return G_SOURCE_REMOVE;
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  // Started hidden (--hidden): the window stays hidden until --toggle, a word or a start shows it.
  if (!self->start_hidden) gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* existing = main_window(application);
  if (existing != nullptr) {
    self->start_hidden = FALSE;
    gtk_widget_show(GTK_WIDGET(existing));
    gtk_window_present(existing);
    return;
  }
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  // Maprisma Settings › App windows (window_style.dart): an RGBA window, so a see-through
  // background shows the desktop (Flutter paints the background itself).
  GdkVisual* rgba_visual = gdk_screen_get_rgba_visual(gtk_widget_get_screen(GTK_WIDGET(window)));
  if (rgba_visual != nullptr) {
    gtk_widget_set_visual(GTK_WIDGET(window), rgba_visual);
    gtk_widget_set_app_paintable(GTK_WIDGET(window), TRUE);
  }
  GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  gtk_widget_show(GTK_WIDGET(header_bar));
  gtk_header_bar_set_title(header_bar, "Maprisma Mail");
  gtk_header_bar_set_show_close_button(header_bar, TRUE);
  gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  gtk_window_set_title(window, "Maprisma Mail");
  gtk_window_set_default_size(window, 1180, 760);
  g_signal_connect(window, "delete-event", G_CALLBACK(delete_event_cb), self);
  gtk_window_set_icon_name(window, APPLICATION_ID);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  gdk_rgba_parse(&background_color, "#000000");
  if (rgba_visual != nullptr) background_color.alpha = 0;
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  // The waiting commands run 20 s after the window was made even if Dart never says "ready"
  // (counted from here, not from the first frame: a hidden start may draw none).
  if (!self->ready) g_timeout_add_seconds(20, ready_fallback_cb, self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "maprisma-mail/window",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->window_channel, window_call_cb, self,
                                            nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name; --toggle is the runner's own.
  gboolean toggle = FALSE, hidden = FALSE, quit = FALSE;
  g_autoptr(GPtrArray) words = g_ptr_array_new_with_free_func(g_free);
  for (gchar** arg = *arguments + 1; *arg != nullptr; arg++) {
    if (g_strcmp0(*arg, "--toggle") == 0) {
      toggle = TRUE;
    } else if (g_strcmp0(*arg, "--hidden") == 0) {
      hidden = TRUE;
    } else if (g_strcmp0(*arg, "--quit") == 0) {
      quit = TRUE;
    } else {
      g_ptr_array_add(words, g_strdup(*arg));
    }
  }
  g_ptr_array_add(words, nullptr);
  self->dart_entrypoint_arguments = g_strdupv((gchar**)words->pdata);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  if (g_application_get_is_remote(application)) {
    // A second start: the first one acts. --hidden asks for nothing (it runs already).
    if (quit) {
      g_action_group_activate_action(G_ACTION_GROUP(application), "quit", nullptr);
    } else if (hidden && !toggle && g_strv_length(self->dart_entrypoint_arguments) == 0) {
      // nothing to do
    } else if (toggle) {
      g_action_group_activate_action(G_ACTION_GROUP(application), "toggle", nullptr);
    } else if (g_strv_length(self->dart_entrypoint_arguments) == 1 &&
               g_strcmp0(self->dart_entrypoint_arguments[0], "--check") == 0) {
      g_action_group_activate_action(G_ACTION_GROUP(application), "check", nullptr);
    } else if (g_strv_length(self->dart_entrypoint_arguments) > 0) {
      g_action_group_activate_action(G_ACTION_GROUP(application), "open",
                                     g_variant_new_strv(self->dart_entrypoint_arguments, -1));
    } else {
      g_application_activate(application);
    }
    *exit_status = 0;
    return TRUE;
  }

  if (quit) {
    // Nothing runs: nothing to end.
    *exit_status = 0;
    return TRUE;
  }
  // --hidden only alone: a toggle or words (--compose, a mailto: link) want the window.
  self->start_hidden = hidden && !toggle && g_strv_length(self->dart_entrypoint_arguments) == 0;
  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Before "ready": the command waits (true); after it: false, run it now.
static gboolean wait_until_ready(MyApplication* self, const gchar* action, GVariant* words) {
  if (self->ready) return FALSE;
  g_autoptr(GVariant) none = g_variant_ref_sink(g_variant_new_strv(nullptr, 0));
  g_ptr_array_add(self->pending, g_variant_ref_sink(g_variant_new("(s@as)", action, words != nullptr ? words : none)));
  return TRUE;
}

// --quit (Quit Maprisma Mail in the bar icon's menu): the app ends, and with it the backend. Not
// while mail waits in the outbox or a message is being written: the window comes up instead.
// It waits until Dart is ready: only then is the outbox known (Dart reads it before "ready").
static void quit_activated(GSimpleAction* action, GVariant* parameter, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (wait_until_ready(self, "quit", nullptr)) return;
  if (self->busy || self->guard) {
    self->start_hidden = FALSE;
    g_application_activate(G_APPLICATION(self));
    return;
  }
  request_quit(self);
}

static gboolean force_quit_cb(gpointer user_data) {
  g_application_quit(G_APPLICATION(user_data));
  return G_SOURCE_REMOVE;
}

// Asks Dart to send what waits for Undo ("quit-request"); Dart answers "quit-now". A Dart that
// does not answer within 30 s (it waits up to 25 s for a restarting backend) does not keep the
// app alive. A second quit meanwhile only asks again (Dart's flush is one for both).
static void request_quit(MyApplication* self) {
  if (self->window_channel == nullptr || !self->ready) {
    g_application_quit(G_APPLICATION(self));
    return;
  }
  fl_method_channel_invoke_method(self->window_channel, "quit-request", nullptr, nullptr, nullptr, nullptr);
  if (!self->quitting) g_timeout_add_seconds(30, force_quit_cb, self);
  self->quitting = TRUE;
}

// --toggle (the bar icon, the applet, Maprisma Shell): a shown window hides, in front or not (a
// click on the bar may take the focus first); a hidden or closed one is shown and brought up.
// One that comes while the window starts runs once Dart is ready (it closes the new window).
static void toggle_activated(GSimpleAction* action, GVariant* parameter, gpointer user_data) {
  GApplication* application = G_APPLICATION(user_data);
  if (wait_until_ready(MY_APPLICATION(user_data), "toggle", nullptr)) return;
  GtkWindow* window = main_window(application);
  if (window != nullptr && gtk_widget_get_visible(GTK_WIDGET(window))) {
    gtk_widget_hide(GTK_WIDGET(window));
    return;
  }
  g_application_activate(application);
}

// A second start's words go to Dart; the window comes up.
static void open_activated(GSimpleAction* action, GVariant* parameter, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (wait_until_ready(self, "open", parameter)) return;
  g_application_activate(G_APPLICATION(self));
  if (self->window_channel == nullptr || parameter == nullptr) return;
  g_autoptr(FlValue) list = fl_value_new_list();
  gsize n = 0;
  g_autofree const gchar** strv = g_variant_get_strv(parameter, &n);
  for (gsize i = 0; i < n; i++) fl_value_append_take(list, fl_value_new_string(strv[i]));
  fl_method_channel_invoke_method(self->window_channel, "open", list, nullptr, nullptr, nullptr);
}

// A second start's --check: Dart checks every account; the window is not shown or raised.
static void check_activated(GSimpleAction* action, GVariant* parameter, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (wait_until_ready(self, "check", nullptr)) return;
  if (self->window_channel == nullptr) return;
  fl_method_channel_invoke_method(self->window_channel, "check", nullptr, nullptr, nullptr, nullptr);
}

// "ready" (or the fallback): the waiting commands run in the order they came.
static void run_pending(MyApplication* self) {
  if (self->ready) return;
  self->ready = TRUE;
  g_autoptr(GPtrArray) pending = self->pending;
  self->pending = g_ptr_array_new_with_free_func((GDestroyNotify)g_variant_unref);
  for (guint i = 0; i < pending->len; i++) {
    GVariant* item = (GVariant*)g_ptr_array_index(pending, i);
    const gchar* action = nullptr;
    g_autoptr(GVariant) words = nullptr;
    g_variant_get(item, "(&s@as)", &action, &words);
    g_action_group_activate_action(G_ACTION_GROUP(self), action,
                                   g_strcmp0(action, "open") == 0 ? words : nullptr);
  }
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
  g_autoptr(GSimpleAction) toggle = g_simple_action_new("toggle", nullptr);
  g_signal_connect(toggle, "activate", G_CALLBACK(toggle_activated), application);
  g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(toggle));
  g_autoptr(GSimpleAction) open = g_simple_action_new("open", G_VARIANT_TYPE_STRING_ARRAY);
  g_signal_connect(open, "activate", G_CALLBACK(open_activated), application);
  g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(open));
  g_autoptr(GSimpleAction) quit = g_simple_action_new("quit", nullptr);
  g_signal_connect(quit, "activate", G_CALLBACK(quit_activated), application);
  g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(quit));
  g_autoptr(GSimpleAction) check = g_simple_action_new("check", nullptr);
  g_signal_connect(check, "activate", G_CALLBACK(check_activated), application);
  g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(check));
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->window_channel);
  g_clear_pointer(&self->pending, g_ptr_array_unref);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {
  self->pending = g_ptr_array_new_with_free_func((GDestroyNotify)g_variant_unref);
}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_DEFAULT_FLAGS, nullptr));
}
