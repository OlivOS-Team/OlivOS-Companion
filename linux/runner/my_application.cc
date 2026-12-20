#include "my_application.h"

#include <fcntl.h>
#include <flutter_linux/flutter_linux.h>
#include <sys/file.h>
#include <unistd.h>

#include "flutter/generated_plugin_registrant.h"

// GtkStatusIcon is the only tray API available in stock GTK 3 packages.
// The project enables -Werror, so silence the deprecation warnings locally.
#if defined(__GNUC__) || defined(__clang__)
#pragma GCC diagnostic ignored "-Wdeprecated-declarations"
#endif

typedef struct {
  gchar* id;
  gchar* label;
  gboolean separator;
} TrayItem;

static void tray_item_free(gpointer data) {
  TrayItem* item = (TrayItem*)data;
  g_free(item->id);
  g_free(item->label);
  g_free(item);
}

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* window;
  FlView* view;
  FlMethodChannel* window_channel;
  GtkStatusIcon* tray_icon;
  GPtrArray* tray_items;
  int tray_lock_fd;
  int runtime_service_lock_fd;
  gboolean headless;
  gboolean close_to_tray;
  gboolean allow_close;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static const gchar* app_title() {
  const gchar* language = g_getenv("LANGUAGE");
  if (language == nullptr || *language == '\0') {
    language = g_getenv("LANG");
  }
  if (language != nullptr && g_str_has_prefix(language, "zh")) {
    return "OlivOS 托盘";
  }
  return "OlivOS Companion";
}

// Returns the refresh rate of the monitor currently containing the window.
static FlMethodResponse* get_refresh_rate(MyApplication* self) {
  if (self->window == nullptr) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new(
        "unavailable", "Could not find window", nullptr));
  }

  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(self->window));
  if (gdk_window == nullptr) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new(
        "unavailable", "Could not read window", nullptr));
  }

  GdkDisplay* display = gdk_window_get_display(gdk_window);
  GdkMonitor* monitor =
      gdk_display_get_monitor_at_window(display, gdk_window);
  if (monitor == nullptr) {
    monitor = gdk_display_get_primary_monitor(display);
  }
  if (monitor == nullptr) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new(
        "unavailable", "Could not read monitor", nullptr));
  }

  const int milli_hz = gdk_monitor_get_refresh_rate(monitor);
  if (milli_hz <= 1000) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new(
        "unavailable", "Display refresh rate is unknown", nullptr));
  }

  g_autoptr(FlValue) result = fl_value_new_int((milli_hz + 500) / 1000);
  return FL_METHOD_RESPONSE(fl_method_success_response_new(result));
}

static gboolean acquire_tray_ownership(MyApplication* self) {
  if (self->tray_lock_fd >= 0) return TRUE;
  const gchar* runtime_dir = g_get_user_runtime_dir();
  if (runtime_dir == nullptr || *runtime_dir == '\0') {
    runtime_dir = g_get_tmp_dir();
  }
  g_autofree gchar* lock_path =
      g_build_filename(runtime_dir, "olivos-companion-tray.lock", nullptr);
  int fd = open(lock_path, O_CREAT | O_RDWR, 0600);
  if (fd < 0) return FALSE;
  if (flock(fd, LOCK_EX | LOCK_NB) != 0) {
    close(fd);
    return FALSE;
  }
  self->tray_lock_fd = fd;
  return TRUE;
}

static void release_tray_ownership(MyApplication* self) {
  if (self->tray_lock_fd >= 0) {
    close(self->tray_lock_fd);
    self->tray_lock_fd = -1;
  }
}

static gboolean acquire_runtime_service_lock(MyApplication* self) {
  if (self->runtime_service_lock_fd >= 0) return TRUE;
  const gchar* runtime_dir = g_get_user_runtime_dir();
  if (runtime_dir == nullptr || *runtime_dir == '\0') {
    runtime_dir = g_get_tmp_dir();
  }
  g_autofree gchar* lock_path = g_build_filename(
      runtime_dir, "olivos-companion-local-runtime-service.lock", nullptr);
  int fd = open(lock_path, O_CREAT | O_RDWR, 0600);
  if (fd < 0) return FALSE;
  if (flock(fd, LOCK_EX | LOCK_NB) != 0) {
    close(fd);
    return FALSE;
  }
  self->runtime_service_lock_fd = fd;
  return TRUE;
}

static void show_main_window(MyApplication* self) {
  if (self->window == nullptr) return;
  gtk_widget_show(GTK_WIDGET(self->window));
  gtk_window_present(self->window);
}

static void invoke_tray_action(MyApplication* self, const gchar* action) {
  if (self->window_channel == nullptr) return;
  g_autoptr(FlValue) args = fl_value_new_string(action);
  fl_method_channel_invoke_method(self->window_channel, "onTrayAction", args,
                                  nullptr, nullptr, nullptr);
}

static void tray_item_activate_cb(GtkMenuItem* item, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* id = (const gchar*)g_object_get_data(G_OBJECT(item), "tray-id");
  if (id == nullptr) return;
  if (g_strcmp0(id, "show") == 0) {
    show_main_window(self);
  } else {
    invoke_tray_action(self, id);
  }
}

static void tray_menu_deactivate_cb(GtkWidget* widget, gpointer user_data) {
  (void)user_data;
  gtk_widget_destroy(widget);
}

static void tray_popup_menu_cb(GtkStatusIcon* status_icon, guint button,
                               guint activate_time, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  (void)status_icon;
  (void)button;
  (void)activate_time;
  GtkWidget* menu = gtk_menu_new();
  if (self->tray_items != nullptr) {
    for (guint i = 0; i < self->tray_items->len; i++) {
      TrayItem* entry = (TrayItem*)g_ptr_array_index(self->tray_items, i);
      if (entry->separator) {
        gtk_menu_shell_append(GTK_MENU_SHELL(menu),
                              gtk_separator_menu_item_new());
        continue;
      }
      GtkWidget* item = gtk_menu_item_new_with_label(
          entry->label != nullptr ? entry->label : "");
      g_object_set_data_full(G_OBJECT(item), "tray-id", g_strdup(entry->id),
                             g_free);
      g_signal_connect(item, "activate", G_CALLBACK(tray_item_activate_cb),
                       self);
      gtk_menu_shell_append(GTK_MENU_SHELL(menu), item);
    }
  }
  gtk_widget_show_all(menu);
  if (self->window != nullptr) {
    gtk_menu_attach_to_widget(GTK_MENU(menu), GTK_WIDGET(self->window),
                              nullptr);
  }
  g_signal_connect(menu, "deactivate", G_CALLBACK(tray_menu_deactivate_cb),
                   nullptr);
  gtk_menu_popup_at_pointer(GTK_MENU(menu), nullptr);
}

static void tray_activate_cb(GtkStatusIcon* status_icon, gpointer user_data) {
  (void)status_icon;
  show_main_window(MY_APPLICATION(user_data));
}

static gboolean window_delete_event_cb(GtkWidget* widget, GdkEvent* event,
                                       gpointer user_data) {
  (void)event;
  MyApplication* self = MY_APPLICATION(user_data);
  if (self->allow_close) return FALSE;
  if (self->close_to_tray && self->tray_icon != nullptr) {
    gtk_widget_hide(widget);
    return TRUE;
  }
  if (self->window_channel != nullptr) {
    fl_method_channel_invoke_method(self->window_channel, "onCloseRequested",
                                    nullptr, nullptr, nullptr, nullptr);
  }
  return TRUE;
}

static gboolean quit_idle_cb(gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (self->window != nullptr) gtk_window_close(self->window);
  return G_SOURCE_REMOVE;
}

static void window_method_call_cb(FlMethodChannel* channel,
                                  FlMethodCall* method_call,
                                  gpointer user_data) {
  (void)channel;
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method_name = fl_method_call_get_name(method_call);
  FlValue* args = fl_method_call_get_args(method_call);

  g_autoptr(FlMethodResponse) response = nullptr;
  if (g_strcmp0(method_name, "getRefreshRate") == 0) {
    response = get_refresh_rate(self);
  } else if (g_strcmp0(method_name, "acquireRuntimeServiceLock") == 0) {
    g_autoptr(FlValue) result_value =
        fl_value_new_bool(acquire_runtime_service_lock(self));
    response =
        FL_METHOD_RESPONSE(fl_method_success_response_new(result_value));
  } else if (g_strcmp0(method_name, "initTray") == 0) {
    const gchar* icon_path = nullptr;
    const gchar* tooltip = "OlivOS Companion";
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* value = fl_value_lookup_string(args, "iconPath");
      if (value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_STRING) {
        icon_path = fl_value_get_string(value);
      }
      value = fl_value_lookup_string(args, "tooltip");
      if (value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_STRING) {
        tooltip = fl_value_get_string(value);
      }
    }
    if (self->tray_icon == nullptr && icon_path != nullptr &&
        acquire_tray_ownership(self)) {
      self->tray_icon = gtk_status_icon_new_from_file(icon_path);
      if (self->tray_icon != nullptr) {
        gtk_status_icon_set_tooltip_text(self->tray_icon, tooltip);
        gtk_status_icon_set_visible(self->tray_icon, TRUE);
        g_signal_connect(self->tray_icon, "popup-menu",
                         G_CALLBACK(tray_popup_menu_cb), self);
        g_signal_connect(self->tray_icon, "activate",
                         G_CALLBACK(tray_activate_cb), self);
      } else {
        release_tray_ownership(self);
      }
    }
    g_autoptr(FlValue) result_value =
        fl_value_new_bool(self->tray_icon != nullptr);
    response =
        FL_METHOD_RESPONSE(fl_method_success_response_new(result_value));
  } else if (g_strcmp0(method_name, "setTrayMenu") == 0) {
    if (self->tray_items == nullptr) {
      self->tray_items = g_ptr_array_new_with_free_func(tray_item_free);
    }
    g_ptr_array_set_size(self->tray_items, 0);
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* items = fl_value_lookup_string(args, "items");
      if (items != nullptr && fl_value_get_type(items) == FL_VALUE_TYPE_LIST) {
        const size_t length = fl_value_get_length(items);
        for (size_t i = 0; i < length; i++) {
          FlValue* entry = fl_value_get_list_value(items, i);
          if (entry == nullptr || fl_value_get_type(entry) != FL_VALUE_TYPE_MAP) {
            continue;
          }
          FlValue* sep = fl_value_lookup_string(entry, "separator");
          const gboolean is_sep = sep != nullptr &&
                                  fl_value_get_type(sep) == FL_VALUE_TYPE_BOOL &&
                                  fl_value_get_bool(sep);
          TrayItem* item = g_new0(TrayItem, 1);
          item->separator = is_sep;
          if (is_sep) {
            item->id = g_strdup("");
            item->label = g_strdup("");
          } else {
            FlValue* id = fl_value_lookup_string(entry, "id");
            FlValue* label = fl_value_lookup_string(entry, "label");
            item->id = g_strdup(
                (id != nullptr && fl_value_get_type(id) == FL_VALUE_TYPE_STRING)
                    ? fl_value_get_string(id)
                    : "");
            item->label = g_strdup(
                (label != nullptr &&
                 fl_value_get_type(label) == FL_VALUE_TYPE_STRING)
                    ? fl_value_get_string(label)
                    : "");
          }
          g_ptr_array_add(self->tray_items, item);
        }
      }
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method_name, "setCloseToTray") == 0) {
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) {
      self->close_to_tray = fl_value_get_bool(args);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method_name, "showWindow") == 0) {
    show_main_window(self);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method_name, "hideWindow") == 0) {
    if (self->window != nullptr) gtk_widget_hide(GTK_WIDGET(self->window));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method_name, "quitApp") == 0) {
    self->allow_close = TRUE;
    g_idle_add(quit_idle_cb, self);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }

  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond(method_call, response, &error)) {
    g_warning("Failed to send window channel response: %s", error->message);
  }
}

static void create_window_channel(MyApplication* self) {
  FlEngine* engine = fl_view_get_engine(self->view);
  FlBinaryMessenger* messenger = fl_engine_get_binary_messenger(engine);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();

  self->window_channel = fl_method_channel_new(
      messenger, "olivos_companion/window", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->window_channel, window_method_call_cb, self, nullptr);
}

static void set_window_icon(GtkWindow* window) {
  g_autofree gchar* executable = g_file_read_link("/proc/self/exe", nullptr);
  if (executable == nullptr) return;

  g_autofree gchar* directory = g_path_get_dirname(executable);
  g_autofree gchar* icon = g_build_filename(
      directory, "data", "flutter_assets", "assets", "branding", "olivos.png",
      nullptr);
  gtk_window_set_icon_from_file(window, icon, nullptr);
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  if (self->headless) return;
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->window = window;
  gtk_window_set_default_size(window, 1280, 720);

  GdkGeometry geometry = {};
  geometry.min_width = 480;
  geometry.min_height = 640;
  gtk_window_set_geometry_hints(window, nullptr, &geometry, GDK_HINT_MIN_SIZE);

  // If you want to use a header bar, uncomment the following lines.
  // Header bars are commonly used in GNOME based desktop environments and
  // allow additional widgets to be added to the title bar.
  // See https://docs.gtk.org/gtk3/class.HeaderBar.html
  // GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  // gtk_widget_show(GTK_WIDGET(header_bar));
  // gtk_header_bar_set_show_close_button(header_bar, TRUE);
  // gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));

  gtk_window_set_title(window, app_title());
  set_window_icon(window);
  g_signal_connect(window, "delete-event", G_CALLBACK(window_delete_event_cb),
                   self);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  self->view = view;
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  create_window_channel(self);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);
  for (gchar** arg = self->dart_entrypoint_arguments; arg != nullptr && *arg;
       ++arg) {
    if (g_strcmp0(*arg, "--local-runtime-service") == 0) {
      self->headless = TRUE;
      break;
    }
  }

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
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
  if (self->tray_icon != nullptr) {
    gtk_status_icon_set_visible(self->tray_icon, FALSE);
    g_clear_object(&self->tray_icon);
  }
  release_tray_ownership(self);
  if (self->runtime_service_lock_fd >= 0) {
    close(self->runtime_service_lock_fd);
    self->runtime_service_lock_fd = -1;
  }
  g_clear_pointer(&self->tray_items, g_ptr_array_unref);
  g_clear_object(&self->window_channel);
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
  self->tray_lock_fd = -1;
  self->runtime_service_lock_fd = -1;
  self->headless = FALSE;
  self->tray_items = g_ptr_array_new_with_free_func(tray_item_free);
}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
