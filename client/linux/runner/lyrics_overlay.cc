#include "lyrics_overlay.h"

#include <string.h>

// From the app's engine: open {x, y, w, h, clickThrough}, close, setClickThrough(bool),
// setBounds {x, y, w, h}, getBounds, workArea, send(message) -> the overlay's "message".
// From the overlay's engine: startDrag, setSize {w, h}, getBounds, send(message) -> the app's
// "overlayMessage". To the app when the window goes away by itself: "overlayClosed".
// Coordinates are logical pixels from the top-left of the screen.
//
// Transparency needs a compositing window manager (without one the strip is drawn on
// black). On Wayland the compositor decides where windows go, so the strip may not open
// exactly where it was snapped.
struct _LyricsOverlay {
  FlMethodChannel* app_channel;
  FlMethodChannel* overlay_channel;
  GtkWindow* window;
  gboolean click_through;
};

static double num_arg(FlValue* map, const char* key, double fallback) {
  if (map == nullptr || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) return fallback;
  FlValue* v = fl_value_lookup_string(map, key);
  if (v == nullptr) return fallback;
  switch (fl_value_get_type(v)) {
    case FL_VALUE_TYPE_FLOAT:
      return fl_value_get_float(v);
    case FL_VALUE_TYPE_INT:
      return static_cast<double>(fl_value_get_int(v));
    default:
      return fallback;
  }
}

static FlValue* rect_value(double x, double y, double w, double h) {
  FlValue* map = fl_value_new_map();
  fl_value_set_string_take(map, "x", fl_value_new_float(x));
  fl_value_set_string_take(map, "y", fl_value_new_float(y));
  fl_value_set_string_take(map, "w", fl_value_new_float(w));
  fl_value_set_string_take(map, "h", fl_value_new_float(h));
  return map;
}

static void apply_click_through(LyricsOverlay* self) {
  if (self->window == nullptr) return;
  GtkWidget* widget = GTK_WIDGET(self->window);
  if (self->click_through) {
    // An empty input region: every click goes to the window underneath.
    cairo_region_t* empty = cairo_region_create();
    gtk_widget_input_shape_combine_region(widget, empty);
    cairo_region_destroy(empty);
  } else {
    gtk_widget_input_shape_combine_region(widget, nullptr);
  }
}

static FlValue* bounds_value(LyricsOverlay* self) {
  if (self->window == nullptr) return fl_value_new_null();
  int x = 0, y = 0, w = 0, h = 0;
  gtk_window_get_position(self->window, &x, &y);
  gtk_window_get_size(self->window, &w, &h);
  return rect_value(x, y, w, h);
}

static FlValue* work_area_value(LyricsOverlay* self) {
  GdkDisplay* display = gdk_display_get_default();
  if (display == nullptr) return fl_value_new_null();
  GdkMonitor* monitor = nullptr;
  if (self->window != nullptr && gtk_widget_get_window(GTK_WIDGET(self->window)) != nullptr) {
    monitor = gdk_display_get_monitor_at_window(display, gtk_widget_get_window(GTK_WIDGET(self->window)));
  }
  if (monitor == nullptr) monitor = gdk_display_get_primary_monitor(display);
  if (monitor == nullptr) monitor = gdk_display_get_monitor(display, 0);
  if (monitor == nullptr) return fl_value_new_null();
  GdkRectangle area;
  gdk_monitor_get_workarea(monitor, &area);
  return rect_value(area.x, area.y, area.width, area.height);
}

static void close_window(LyricsOverlay* self) {
  g_clear_object(&self->overlay_channel);
  if (self->window != nullptr) {
    GtkWindow* window = self->window;
    self->window = nullptr;
    gtk_widget_destroy(GTK_WIDGET(window));
  }
}

static void first_frame_cb(LyricsOverlay* self, FlView* view) {
  if (self->window == nullptr) return;
  gtk_widget_show(GTK_WIDGET(self->window));
  apply_click_through(self);
}

// The window manager closed it (or the session is ending): that is turning it off.
static gboolean delete_cb(GtkWidget* widget, GdkEvent* event, gpointer user_data) {
  LyricsOverlay* self = static_cast<LyricsOverlay*>(user_data);
  close_window(self);
  fl_method_channel_invoke_method(self->app_channel, "overlayClosed", nullptr, nullptr, nullptr,
                                  nullptr);
  return TRUE;
}

static void start_drag(LyricsOverlay* self) {
  if (self->window == nullptr) return;
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(self->window));
  GdkDevice* pointer = gdk_seat_get_pointer(gdk_display_get_default_seat(display));
  gint x = 0, y = 0;
  gdk_device_get_position(pointer, nullptr, &x, &y);
  gtk_window_begin_move_drag(self->window, 1, x, y, GDK_CURRENT_TIME);
}

static void overlay_method_cb(FlMethodChannel* channel, FlMethodCall* call, gpointer user_data) {
  LyricsOverlay* self = static_cast<LyricsOverlay*>(user_data);
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (strcmp(method, "send") == 0) {
    fl_method_channel_invoke_method(self->app_channel, "overlayMessage", args, nullptr, nullptr,
                                    nullptr);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "startDrag") == 0) {
    start_drag(self);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "setSize") == 0) {
    if (self->window != nullptr) {
      int w = static_cast<int>(num_arg(args, "w", 0));
      int h = static_cast<int>(num_arg(args, "h", 0));
      if (w > 0 && h > 0) gtk_window_resize(self->window, w, h);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "getBounds") == 0) {
    g_autoptr(FlValue) result = bounds_value(self);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

static void open_window(LyricsOverlay* self, FlValue* args) {
  int x = static_cast<int>(num_arg(args, "x", 0));
  int y = static_cast<int>(num_arg(args, "y", 0));
  int w = static_cast<int>(num_arg(args, "w", 900));
  int h = static_cast<int>(num_arg(args, "h", 124));
  FlValue* ct = args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP
                    ? fl_value_lookup_string(args, "clickThrough")
                    : nullptr;
  self->click_through =
      ct != nullptr && fl_value_get_type(ct) == FL_VALUE_TYPE_BOOL && fl_value_get_bool(ct);
  if (self->window != nullptr) {
    gtk_window_move(self->window, x, y);
    gtk_window_resize(self->window, w, h);
    apply_click_through(self);
    return;
  }

  GtkWindow* window = GTK_WINDOW(gtk_window_new(GTK_WINDOW_TOPLEVEL));
  self->window = window;
  gtk_window_set_title(window, "Mesic lyrics");
  gtk_window_set_decorated(window, FALSE);
  gtk_window_set_resizable(window, TRUE);
  gtk_window_set_skip_taskbar_hint(window, TRUE);
  gtk_window_set_skip_pager_hint(window, TRUE);
  gtk_window_set_keep_above(window, TRUE);
  gtk_window_set_accept_focus(window, FALSE);
  gtk_window_set_focus_on_map(window, FALSE);
  gtk_window_set_type_hint(window, GDK_WINDOW_TYPE_HINT_UTILITY);
  gtk_window_stick(window);  // on every workspace
  GdkScreen* screen = gtk_widget_get_screen(GTK_WIDGET(window));
  GdkVisual* visual = gdk_screen_get_rgba_visual(screen);
  if (visual != nullptr) gtk_widget_set_visual(GTK_WIDGET(window), visual);
  gtk_widget_set_app_paintable(GTK_WIDGET(window), TRUE);
  GdkGeometry geometry;
  geometry.min_width = 220;
  geometry.min_height = 56;
  gtk_window_set_geometry_hints(window, nullptr, &geometry, GDK_HINT_MIN_SIZE);
  gtk_window_set_default_size(window, w, h);
  gtk_window_move(window, x, y);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  char* entry_args[] = {const_cast<char*>("--lyrics-overlay"), nullptr};
  fl_dart_project_set_dart_entrypoint_arguments(project, entry_args);
  FlView* view = fl_view_new(project);
  GdkRGBA clear = {0, 0, 0, 0};
  fl_view_set_background_color(view, &clear);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));
  // Shown once the overlay has drawn: no empty frame first.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb), self);
  g_signal_connect(window, "delete-event", G_CALLBACK(delete_cb), self);
  gtk_widget_realize(GTK_WIDGET(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->overlay_channel =
      fl_method_channel_new(fl_engine_get_binary_messenger(fl_view_get_engine(view)),
                            "mesic/lyrics_overlay", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->overlay_channel, overlay_method_cb, self,
                                            nullptr);
}

static void app_method_cb(FlMethodChannel* channel, FlMethodCall* call, gpointer user_data) {
  LyricsOverlay* self = static_cast<LyricsOverlay*>(user_data);
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (strcmp(method, "open") == 0) {
    open_window(self, args);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "close") == 0) {
    close_window(self);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "setClickThrough") == 0) {
    self->click_through = args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL &&
                          fl_value_get_bool(args);
    apply_click_through(self);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "setBounds") == 0) {
    if (self->window != nullptr) {
      gtk_window_move(self->window, static_cast<int>(num_arg(args, "x", 0)),
                      static_cast<int>(num_arg(args, "y", 0)));
      gtk_window_resize(self->window, static_cast<int>(num_arg(args, "w", 900)),
                        static_cast<int>(num_arg(args, "h", 124)));
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(method, "getBounds") == 0) {
    g_autoptr(FlValue) result = bounds_value(self);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(method, "workArea") == 0) {
    g_autoptr(FlValue) result = work_area_value(self);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(method, "send") == 0) {
    if (self->overlay_channel != nullptr) {
      fl_method_channel_invoke_method(self->overlay_channel, "message", args, nullptr, nullptr,
                                      nullptr);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

LyricsOverlay* lyrics_overlay_new(FlBinaryMessenger* app_messenger) {
  LyricsOverlay* self = g_new0(LyricsOverlay, 1);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->app_channel =
      fl_method_channel_new(app_messenger, "mesic/lyrics_overlay", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->app_channel, app_method_cb, self, nullptr);
  return self;
}

void lyrics_overlay_free(LyricsOverlay* self) {
  if (self == nullptr) return;
  close_window(self);
  g_clear_object(&self->app_channel);
  g_free(self);
}
