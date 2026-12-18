#include "my_application.h"

#include <stdio.h>
#include <string.h>

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"
#include "lyrics_overlay.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  // "mesic/window" (lib/core/platform/window_mode.dart): full screen and keep-awake for the
  // full-screen player.
  FlMethodChannel* window_channel;
  GtkWindow* window;
  guint inhibit_cookie;
  gboolean fullscreen;
  // Without a window manager that understands _NET_WM_STATE_FULLSCREEN (bare X servers),
  // full screen is done by hand: the window is moved over the whole monitor and back.
  gboolean emulated;
  GdkRectangle saved;
  // A hand-made leave asked the X server to put the window back at `saved`, and the window
  // hasn't got there yet. Until it has, the window's size and position still read as full
  // screen, so a quick re-enter keeps `saved` instead of reading them.
  gboolean restoring;
  guint restore_timeout;
  // Desktop extras (lib/core/platform/desktop_window.dart): the mini player window, keep it
  // above other windows, and closing to the tray icon instead of quitting.
  gboolean mini;
  GdkRectangle before_mini;
  gboolean close_to_tray;
  // Desktop lyrics (lyrics_overlay.cc): a second window and engine, made on demand.
  LyricsOverlay* lyrics_overlay;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// The window icon ships in the bundle (data/flutter_assets/assets/brand/icon.png); the .deb
// also installs it as the "app.mesic.player" theme icon.
static void set_window_icon(GtkWindow* window) {
  g_autofree gchar* exe = g_file_read_link("/proc/self/exe", nullptr);
  if (exe != nullptr) {
    g_autofree gchar* dir = g_path_get_dirname(exe);
    g_autofree gchar* icon = g_build_filename(
        dir, "data", "flutter_assets", "assets", "brand", "icon.png", nullptr);
    if (g_file_test(icon, G_FILE_TEST_EXISTS) &&
        gtk_window_set_icon_from_file(window, icon, nullptr)) {
      return;
    }
  }
  gtk_window_set_icon_name(window, APPLICATION_ID);
}

static void send_fullscreen_changed(MyApplication* self, gboolean full) {
  if (self->window_channel == nullptr) return;
  g_autoptr(FlValue) arg = fl_value_new_bool(full);
  fl_method_channel_invoke_method(self->window_channel, "fullScreenChanged", arg,
                                  nullptr, nullptr, nullptr);
}

static gboolean wm_supports_fullscreen(GtkWindow* window) {
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    return gdk_x11_screen_supports_net_wm_hint(
        screen, gdk_atom_intern_static_string("_NET_WM_STATE_FULLSCREEN"));
  }
#endif
  return TRUE;
}

static void stop_restoring(MyApplication* self) {
  self->restoring = FALSE;
  if (self->restore_timeout != 0) {
    g_source_remove(self->restore_timeout);
    self->restore_timeout = 0;
  }
}

// The window never reported the restored geometry (a size hint or the server adjusted it):
// stop waiting, so the next enter reads the window again.
static gboolean restore_timeout_cb(gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  self->restore_timeout = 0;
  self->restoring = FALSE;
  return G_SOURCE_REMOVE;
}

static gboolean configure_cb(GtkWidget* widget, GdkEventConfigure* event,
                             gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (self->restoring && event->width == self->saved.width &&
      event->height == self->saved.height) {
    stop_restoring(self);
  }
  return FALSE;
}

static void set_fullscreen(MyApplication* self, gboolean on) {
  GtkWindow* window = self->window;
  if (window == nullptr) return;
  // No early return on `on == self->fullscreen` for a real window manager: `fullscreen` only
  // changes once the WM answers, so a quick enter-then-leave would skip the leave and strand
  // the window in full screen. gtk_window_(un)fullscreen are no-ops when already there.
  if (on && self->emulated) return;
  if (on && !self->fullscreen && !wm_supports_fullscreen(window)) {
    GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(window));
    GdkMonitor* monitor = gdk_display_get_monitor_at_window(
        display, gtk_widget_get_window(GTK_WIDGET(window)));
    GdkRectangle area = {0, 0, 0, 0};
    if (monitor != nullptr) gdk_monitor_get_geometry(monitor, &area);
    if (area.width <= 0 || area.height <= 0) return;
    // The saved geometry is only ever read from a window that is neither in nor on its way
    // out of full screen. While a leave is still settling (late configure events, slow frames
    // on a bare X server), the window can still read as covering the monitor: that is never
    // taken as the size to come back to once there is one.
    if (!self->restoring) {
      GdkRectangle now = {0, 0, 0, 0};
      gtk_window_get_position(window, &now.x, &now.y);
      gtk_window_get_size(window, &now.width, &now.height);
      gboolean covers = now.width >= area.width && now.height >= area.height;
      if (!covers || self->saved.width <= 0) self->saved = now;
    }
    stop_restoring(self);
    self->emulated = TRUE;
    self->fullscreen = TRUE;
    gtk_window_move(window, area.x, area.y);
    gtk_window_resize(window, area.width, area.height);
    send_fullscreen_changed(self, TRUE);
    return;
  }
  if (!on && self->emulated) {
    self->emulated = FALSE;
    self->fullscreen = FALSE;
    stop_restoring(self);
    self->restoring = TRUE;
    self->restore_timeout = g_timeout_add(1500, restore_timeout_cb, self);
    gtk_window_resize(window, self->saved.width, self->saved.height);
    gtk_window_move(window, self->saved.x, self->saved.y);
    send_fullscreen_changed(self, FALSE);
    return;
  }
  // The window manager answers through "window-state-event".
  if (on) {
    gtk_window_fullscreen(window);
  } else {
    gtk_window_unfullscreen(window);
  }
}

static void set_keep_screen_on(MyApplication* self, gboolean on) {
  if (on && self->inhibit_cookie == 0 && self->window != nullptr) {
    self->inhibit_cookie = gtk_application_inhibit(
        GTK_APPLICATION(self), self->window, GTK_APPLICATION_INHIBIT_IDLE,
        "Playing in full screen");
  } else if (!on && self->inhibit_cookie != 0) {
    gtk_application_uninhibit(GTK_APPLICATION(self), self->inhibit_cookie);
    self->inhibit_cookie = 0;
  }
}

// The phone layout's minimum (Flutter switches to it on narrow windows), or the mini
// player's much smaller one.
static void set_min_size(GtkWindow* window, gboolean mini) {
  GdkGeometry geometry;
  geometry.min_width = mini ? 280 : 360;
  geometry.min_height = mini ? 96 : 560;
  gtk_window_set_geometry_hints(window, nullptr, &geometry, GDK_HINT_MIN_SIZE);
}

// Mini player: a small window where the big one was; leaving puts the big one back.
static void set_mini(MyApplication* self, gboolean on) {
  GtkWindow* window = self->window;
  if (window == nullptr || on == self->mini) return;
  self->mini = on;
  if (on) {
    if (self->fullscreen) set_fullscreen(self, FALSE);
    gtk_window_unmaximize(window);
    gtk_window_get_position(window, &self->before_mini.x, &self->before_mini.y);
    gtk_window_get_size(window, &self->before_mini.width, &self->before_mini.height);
    set_min_size(window, TRUE);
    gtk_window_resize(window, 380, 132);
  } else {
    set_min_size(window, FALSE);
    if (self->before_mini.width > 0) {
      gtk_window_resize(window, self->before_mini.width, self->before_mini.height);
      gtk_window_move(window, self->before_mini.x, self->before_mini.y);
    }
  }
}

static void show_window(MyApplication* self) {
  if (self->window == nullptr) return;
  gtk_widget_show(GTK_WIDGET(self->window));
  gtk_window_present(self->window);
}

// The title bar's close button: hide to the tray when the app asked for it.
static gboolean delete_cb(GtkWidget* widget, GdkEvent* event, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (!self->close_to_tray) return FALSE;
  gtk_widget_hide(widget);
  return TRUE;
}

static gboolean window_state_cb(GtkWidget* widget, GdkEventWindowState* event,
                                gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if ((event->changed_mask & GDK_WINDOW_STATE_FULLSCREEN) && !self->emulated) {
    gboolean full = (event->new_window_state & GDK_WINDOW_STATE_FULLSCREEN) != 0;
    if (full != self->fullscreen) {
      self->fullscreen = full;
      send_fullscreen_changed(self, full);
    }
  }
  return FALSE;
}

static void window_method_cb(FlMethodChannel* channel, FlMethodCall* call,
                             gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  gboolean flag = args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL &&
                  fl_value_get_bool(args);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (strcmp(method, "setFullScreen") == 0) {
    set_fullscreen(self, flag);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "isFullScreen") == 0) {
    g_autoptr(FlValue) result = fl_value_new_bool(self->fullscreen);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(method, "setKeepScreenOn") == 0) {
    set_keep_screen_on(self, flag);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "isPowerSave") == 0) {
    g_autoptr(FlValue) result = fl_value_new_bool(FALSE);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(method, "setMiniMode") == 0) {
    set_mini(self, flag);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "setAlwaysOnTop") == 0) {
    if (self->window != nullptr) gtk_window_set_keep_above(self->window, flag);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "setCloseToTray") == 0) {
    self->close_to_tray = flag;
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "showWindow") == 0) {
    show_window(self);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "hideWindow") == 0) {
    if (self->window != nullptr) gtk_widget_hide(GTK_WIDGET(self->window));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "isWindowVisible") == 0) {
    g_autoptr(FlValue) result = fl_value_new_bool(
        self->window != nullptr && gtk_widget_get_visible(GTK_WIDGET(self->window)));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(method, "quit") == 0) {
    self->close_to_tray = FALSE;
    if (self->window != nullptr) gtk_window_close(self->window);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

// Implements GApplication::activate. A second launch (or a mesic:// link) activates the
// running instance, which just brings its window forward.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  GList* windows = gtk_application_get_windows(GTK_APPLICATION(application));
  if (windows != nullptr) {
    // Hidden in the tray or not: show it.
    gtk_widget_show(GTK_WIDGET(windows->data));
    gtk_window_present(GTK_WINDOW(windows->data));
    return;
  }

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  // Default 1280x800; MESIC_WINDOW_SIZE=WxH overrides it (screenshots, phone-size testing).
  int width = 1280, height = 800;
  const char* size_env = g_getenv("MESIC_WINDOW_SIZE");
  if (size_env != nullptr) {
    int w = 0, h = 0;
    if (sscanf(size_env, "%dx%d", &w, &h) == 2 && w > 0 && h > 0) {
      width = w;
      height = h;
    }
  }
  gtk_window_set_default_size(window, width, height);
  // Narrow windows switch to the phone layout, so the minimum stays phone-sized.
  set_min_size(window, FALSE);
  gtk_window_set_position(window, GTK_WIN_POS_CENTER);
  gtk_window_set_title(window, "Mesic");
  set_window_icon(window);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // The app's dark background, so there is no flash before the first frame.
  gdk_rgba_parse(&background_color, "#09090B");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  self->window = window;
  g_signal_connect(window, "window-state-event", G_CALLBACK(window_state_cb), self);
  g_signal_connect(window, "configure-event", G_CALLBACK(configure_cb), self);
  g_signal_connect(window, "delete-event", G_CALLBACK(delete_cb), self);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "mesic/window",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->window_channel, window_method_cb,
                                            self, nullptr);
  self->lyrics_overlay =
      lyrics_overlay_new(fl_engine_get_binary_messenger(fl_view_get_engine(view)));

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line. Registers (becoming the primary instance, or
// a remote for the one already running), activates, then lets GApplication forward the
// command line to the primary: app_links reads mesic:// links from its "command-line" signal.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return FALSE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  stop_restoring(self);
  if (self->inhibit_cookie != 0) {
    gtk_application_uninhibit(GTK_APPLICATION(self), self->inhibit_cookie);
    self->inhibit_cookie = 0;
  }
  g_clear_object(&self->window_channel);
  g_clear_pointer(&self->lyrics_overlay, lyrics_overlay_free);
  self->window = nullptr;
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

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  // Single instance through the D-Bus session bus. Without a configured session bus
  // (containers, headless test runs) or with MESIC_MULTI_INSTANCE set, every launch is its
  // own instance: GLib would otherwise try to autolaunch a bus per X display.
  GApplicationFlags flags = G_APPLICATION_HANDLES_COMMAND_LINE;
  if (g_getenv("DBUS_SESSION_BUS_ADDRESS") == nullptr ||
      g_getenv("MESIC_MULTI_INSTANCE") != nullptr) {
    flags = (GApplicationFlags)(flags | G_APPLICATION_NON_UNIQUE);
  }

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     flags, nullptr));
}
