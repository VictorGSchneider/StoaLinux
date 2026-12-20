/*  ╔══════════════════════════════════════════════════════════════╗
 *  ║  STOA LINUX — Thunar extension                                ║
 *  ║  "Look within things; let neither their quality nor their     ║
 *  ║   worth escape you."                     — Marcus Aurelius    ║
 *  ╚══════════════════════════════════════════════════════════════╝
 *
 *  Properties gets a "Stoa" page: what a file really is (signature, byte
 *  histogram, a first look, checksums), or what fills a folder. The context
 *  menu gets the disk map (stoa-footprint) and folder rules (stoa-sift).
 *
 *  This runs inside Thunar, so it only draws and starts programs: reading and
 *  measuring happen in scripts/files/stoa-inspect.py, in another process, and
 *  closing the dialog cancels it. Built and installed by
 *  setup/enable-thunar-plugin.sh.
 */

#include <string.h>
#include <thunarx/thunarx.h>

G_MODULE_EXPORT void thunar_extension_initialize (ThunarxProviderPlugin *plugin);
G_MODULE_EXPORT void thunar_extension_shutdown (void);
G_MODULE_EXPORT void thunar_extension_list_types (const GType **types, gint *n_types);

/* ── Running the stoa-* programs ─────────────────────────────────── */

static gchar *
stoa_bin (const gchar *name)
{
  gchar *path = g_build_filename (g_get_home_dir (), ".local", "bin", name, NULL);
  if (g_file_test (path, G_FILE_TEST_IS_EXECUTABLE))
    return path;
  g_free (path);
  return g_find_program_in_path (name);
}

static void
start (const gchar *name, const gchar *flag, const gchar *path)
{
  gchar *bin = stoa_bin (name);
  if (bin == NULL)
    return;
  const gchar *argv[4] = { bin, flag ? flag : path, flag ? path : NULL, NULL };
  GError *error = NULL;
  if (!g_spawn_async (NULL, (gchar **) argv, NULL, G_SPAWN_DEFAULT, NULL, NULL, NULL, &error))
    {
      g_warning ("thunar-stoa: %s", error->message);
      g_error_free (error);
    }
  g_free (bin);
}

/* Local path of a file, or NULL (trash:, sftp:, …). */
static gchar *
local_path (ThunarxFileInfo *info)
{
  GFile *file = thunarx_file_info_get_location (info);
  gchar *path = g_file_has_uri_scheme (file, "file") ? g_file_get_path (file) : NULL;
  g_object_unref (file);
  return path;
}

/* ── The Properties page ─────────────────────────────────────────── */

typedef struct
{
  gchar        *path;
  GCancellable *cancel;
  GtkWidget    *box;       /* everything */
  GtkWidget    *rows;      /* the grid of facts */
  GtkWidget    *status;
  GtkWidget    *sums;      /* button, or NULL on folders */
  gint          n_rows;
  guint         hist[256];
} Page;

static void
page_free (gpointer data)
{
  Page *page = data;
  g_object_unref (page->cancel);
  g_free (page->path);
  g_free (page);
}

static gboolean
draw_hist (GtkWidget *area, cairo_t *cr, gpointer data)
{
  const Page *page = data;
  const gint  w = gtk_widget_get_allocated_width (area);
  const gint  h = gtk_widget_get_allocated_height (area);
  guint       top = 1;

  for (gint i = 0; i < 256; i++)
    top = MAX (top, page->hist[i]);
  cairo_set_source_rgb (cr, 0x1a / 255.0, 0x17 / 255.0, 0x14 / 255.0);
  cairo_paint (cr);
  for (gint i = 0; i < 256; i++)
    {
      if (page->hist[i] == 0)
        continue;
      /* Bronze for the printable range, stone for the rest. */
      if (i >= 32 && i < 127)
        cairo_set_source_rgb (cr, 0xc4 / 255.0, 0x9a / 255.0, 0x5c / 255.0);
      else
        cairo_set_source_rgb (cr, 0x8a / 255.0, 0x84 / 255.0, 0x78 / 255.0);
      const gdouble bar = MAX (1.0, (h - 2.0) * page->hist[i] / top);
      cairo_rectangle (cr, i * w / 256.0, h - bar, MAX (1.0, w / 256.0 - 0.3), bar);
      cairo_fill (cr);
    }
  return FALSE;
}

static GtkWidget *
text_label (const gchar *text, gboolean mono)
{
  GtkWidget *label = gtk_label_new (text);
  gtk_label_set_xalign (GTK_LABEL (label), 0.0);
  gtk_label_set_selectable (GTK_LABEL (label), TRUE);
  gtk_widget_set_can_focus (label, FALSE);
  if (mono)
    {
      PangoAttrList *attrs = pango_attr_list_new ();
      pango_attr_list_insert (attrs, pango_attr_family_new ("monospace"));
      pango_attr_list_insert (attrs, pango_attr_scale_new (0.85));
      gtk_label_set_attributes (GTK_LABEL (label), attrs);
      pango_attr_list_unref (attrs);
    }
  return label;
}

static void
add_row (Page *page, const gchar *name, const gchar *value, gboolean mono)
{
  GtkWidget *left = gtk_label_new (name);
  GtkWidget *right = text_label (value, mono);
  gtk_label_set_xalign (GTK_LABEL (left), 1.0);
  gtk_label_set_yalign (GTK_LABEL (left), 0.0);
  gtk_style_context_add_class (gtk_widget_get_style_context (left), "dim-label");
  gtk_label_set_line_wrap (GTK_LABEL (right), TRUE);
  gtk_label_set_line_wrap_mode (GTK_LABEL (right), PANGO_WRAP_WORD_CHAR);
  gtk_label_set_max_width_chars (GTK_LABEL (right), 52);
  gtk_widget_set_hexpand (right, TRUE);
  gtk_grid_attach (GTK_GRID (page->rows), left, 0, page->n_rows, 1, 1);
  gtk_grid_attach (GTK_GRID (page->rows), right, 1, page->n_rows, 1, 1);
  page->n_rows++;
}

static void
add_bar (Page *page, const gchar *part, const gchar *size, const gchar *name)
{
  GtkWidget *line = gtk_box_new (GTK_ORIENTATION_HORIZONTAL, 8);
  GtkWidget *bar = gtk_level_bar_new ();
  GtkWidget *label = text_label (name, FALSE);
  gtk_level_bar_set_value (GTK_LEVEL_BAR (bar), CLAMP (g_ascii_strtod (part, NULL), 0.0, 1.0));
  gtk_widget_set_size_request (bar, 110, -1);
  gtk_widget_set_valign (bar, GTK_ALIGN_CENTER);
  gtk_label_set_ellipsize (GTK_LABEL (label), PANGO_ELLIPSIZE_MIDDLE);
  gtk_box_pack_start (GTK_BOX (line), bar, FALSE, FALSE, 0);
  gtk_box_pack_start (GTK_BOX (line), label, TRUE, TRUE, 0);
  GtkWidget *left = gtk_label_new (size);
  gtk_label_set_xalign (GTK_LABEL (left), 1.0);
  gtk_grid_attach (GTK_GRID (page->rows), left, 0, page->n_rows, 1, 1);
  gtk_grid_attach (GTK_GRID (page->rows), line, 1, page->n_rows, 1, 1);
  page->n_rows++;
}

/* Lines of stoa-inspect --plugin: kind, then its fields, tab-separated. */
static void
fill (Page *page, const gchar *output, gboolean mono)
{
  GString *text = g_string_new (NULL);
  gchar  **lines = g_strsplit (output, "\n", -1);

  for (gchar **line = lines; *line != NULL; line++)
    {
      gchar     **f = g_strsplit (*line, "\t", -1);
      const guint n = g_strv_length (f);
      if (n == 3 && strcmp (f[0], "row") == 0)
        add_row (page, f[1], f[2], mono);
      else if (n == 4 && strcmp (f[0], "bar") == 0)
        add_bar (page, f[1], f[2], f[3]);
      else if (n == 2 && strcmp (f[0], "text") == 0)
        g_string_append_printf (text, "%s%s", text->len ? "\n" : "", f[1]);
      else if (n == 2 && strcmp (f[0], "hist") == 0)
        {
          gchar **c = g_strsplit (f[1], ",", 256);
          for (gint i = 0; i < 256 && c[i] != NULL; i++)
            page->hist[i] = (guint) g_ascii_strtoull (c[i], NULL, 10);
          g_strfreev (c);
          GtkWidget *area = gtk_drawing_area_new ();
          gtk_widget_set_size_request (area, 256, 70);
          gtk_widget_set_tooltip_text (area, "How often each byte value appears, 00 to ff. "
                                             "Bronze is the printable range.");
          g_signal_connect (area, "draw", G_CALLBACK (draw_hist), page);
          gtk_box_pack_start (GTK_BOX (page->box), area, FALSE, FALSE, 0);
        }
      g_strfreev (f);
    }
  if (text->len > 0)
    {
      GtkWidget *scroll = gtk_scrolled_window_new (NULL, NULL);
      gtk_scrolled_window_set_shadow_type (GTK_SCROLLED_WINDOW (scroll), GTK_SHADOW_IN);
      gtk_scrolled_window_set_min_content_height (GTK_SCROLLED_WINDOW (scroll), 150);
      gtk_container_add (GTK_CONTAINER (scroll), text_label (text->str, TRUE));
      gtk_box_pack_start (GTK_BOX (page->box), scroll, TRUE, TRUE, 0);
    }
  g_string_free (text, TRUE);
  g_strfreev (lines);
  gtk_widget_show_all (page->box);
}

typedef struct { Page *page; gboolean sums; } Job;

static void
job_done (GObject *source, GAsyncResult *result, gpointer data)
{
  GSubprocess *proc = G_SUBPROCESS (source);
  Job         *job = data;
  gchar       *out = NULL, *err = NULL;
  GError      *error = NULL;
  const gboolean ok = g_subprocess_communicate_utf8_finish (proc, result, &out, &err, &error);

  if (g_error_matches (error, G_IO_ERROR, G_IO_ERROR_CANCELLED))
    g_subprocess_force_exit (proc);     /* the dialog closed: job->page is gone */
  else if (!ok || !g_subprocess_get_successful (proc))
    {
      const gchar *why = error ? error->message : (err && *err ? g_strstrip (err) : "could not be read");
      gtk_label_set_text (GTK_LABEL (job->page->status), why);
    }
  else
    {
      fill (job->page, out, job->sums);
      gtk_widget_hide (job->page->status);
      if (job->sums)
        gtk_widget_hide (job->page->sums);
    }
  g_clear_error (&error);
  g_free (out);
  g_free (err);
  g_free (job);
}

static void
run_job (Page *page, gboolean sums)
{
  GError *error = NULL;
  gchar  *bin = stoa_bin ("stoa-inspect");
  if (bin == NULL)
    {
      gtk_label_set_text (GTK_LABEL (page->status), "stoa-inspect is not installed — run install.sh");
      return;
    }
  gtk_label_set_text (GTK_LABEL (page->status), sums ? "Adding up the whole file…" : "Reading…");
  gtk_widget_show (page->status);
  const gchar *argv[] = { bin, "--plugin", page->path, NULL, NULL };
  if (sums)
    {
      argv[2] = "--sums";
      argv[3] = page->path;
    }
  GSubprocess *proc = g_subprocess_newv (argv, G_SUBPROCESS_FLAGS_STDOUT_PIPE | G_SUBPROCESS_FLAGS_STDERR_PIPE, &error);
  if (proc == NULL)
    {
      gtk_label_set_text (GTK_LABEL (page->status), error->message);
      g_error_free (error);
    }
  else
    {
      Job *job = g_new0 (Job, 1);
      job->page = page;
      job->sums = sums;
      g_subprocess_communicate_utf8_async (proc, NULL, page->cancel, job_done, job);
      g_object_unref (proc);
    }
  g_free (bin);
}

static void
sums_clicked (GtkButton *button, gpointer data)
{
  gtk_widget_set_sensitive (GTK_WIDGET (button), FALSE);
  run_job (data, TRUE);
}

static void
map_clicked (GtkButton *button, gpointer data)
{
  (void) button;
  start ("stoa-footprint", NULL, ((Page *) data)->path);
}

static void
page_destroyed (GtkWidget *widget, gpointer data)
{
  (void) widget;
  g_cancellable_cancel (((Page *) data)->cancel);
}

static GtkWidget *
page_new (gchar *path, gboolean folder)
{
  GtkWidget *widget = thunarx_property_page_new ("Stoa");
  Page      *page = g_new0 (Page, 1);
  page->path = path;
  page->cancel = g_cancellable_new ();
  page->box = gtk_box_new (GTK_ORIENTATION_VERTICAL, 10);
  gtk_container_set_border_width (GTK_CONTAINER (page->box), 12);
  page->rows = gtk_grid_new ();
  gtk_grid_set_row_spacing (GTK_GRID (page->rows), 6);
  gtk_grid_set_column_spacing (GTK_GRID (page->rows), 12);
  page->status = gtk_label_new (NULL);
  gtk_label_set_xalign (GTK_LABEL (page->status), 0.0);
  gtk_label_set_line_wrap (GTK_LABEL (page->status), TRUE);
  gtk_box_pack_start (GTK_BOX (page->box), page->rows, FALSE, FALSE, 0);
  gtk_box_pack_start (GTK_BOX (page->box), page->status, FALSE, FALSE, 0);

  GtkWidget *button = gtk_button_new_with_label (folder ? "Open the disk map" : "Checksums");
  g_signal_connect (button, "clicked", folder ? G_CALLBACK (map_clicked) : G_CALLBACK (sums_clicked), page);
  gtk_widget_set_halign (button, GTK_ALIGN_START);
  gtk_box_pack_end (GTK_BOX (page->box), button, FALSE, FALSE, 0);
  page->sums = folder ? NULL : button;

  gtk_container_add (GTK_CONTAINER (widget), page->box);
  g_signal_connect (widget, "destroy", G_CALLBACK (page_destroyed), page);
  g_object_set_data_full (G_OBJECT (widget), "stoa-page", page, page_free);
  gtk_widget_show_all (widget);
  run_job (page, FALSE);
  return widget;
}

/* ── The provider ────────────────────────────────────────────────── */

typedef struct { GObject parent; } StoaProvider;
typedef struct { GObjectClass parent; } StoaProviderClass;

static GType stoa_provider_type = 0;

static GList *
get_pages (ThunarxPropertyPageProvider *provider, GList *files)
{
  (void) provider;
  if (files == NULL || files->next != NULL)
    return NULL;
  ThunarxFileInfo *info = THUNARX_FILE_INFO (files->data);
  const gboolean   folder = thunarx_file_info_is_directory (info);
  gchar           *path = local_path (info);
  if (path == NULL)
    return NULL;
  if (!folder && !g_file_test (path, G_FILE_TEST_IS_REGULAR))
    {
      g_free (path);
      return NULL;
    }
  return g_list_prepend (NULL, page_new (path, folder));
}

static void
item_activated (ThunarxMenuItem *item, gpointer data)
{
  (void) data;
  start (g_object_get_data (G_OBJECT (item), "stoa-program"), g_object_get_data (G_OBJECT (item), "stoa-flag"),
         g_object_get_data (G_OBJECT (item), "stoa-path"));
}

static ThunarxMenuItem *
item_new (const gchar *id, const gchar *text, const gchar *tip, const gchar *icon,
          const gchar *program, const gchar *flag, const gchar *path)
{
  ThunarxMenuItem *item = thunarx_menu_item_new (id, text, tip, icon);
  /* Literals, except for the path. */
  g_object_set_data (G_OBJECT (item), "stoa-program", (gpointer) program);
  g_object_set_data (G_OBJECT (item), "stoa-flag", (gpointer) flag);
  g_object_set_data_full (G_OBJECT (item), "stoa-path", g_strdup (path), g_free);
  g_signal_connect (item, "activate", G_CALLBACK (item_activated), NULL);
  return item;
}

static GList *
folder_items (ThunarxFileInfo *folder)
{
  gchar *path = local_path (folder);
  if (path == NULL)
    return NULL;
  GList *items = NULL;
  items = g_list_append (items, item_new ("Stoa::map", "What Fills This Folder", "Open the disk map here",
                                          "drive-harddisk", "stoa-footprint", NULL, path));
  items = g_list_append (items, item_new ("Stoa::rules", "Folder Rules…",
                                          "File what lands here by rules, with preview and undo",
                                          "folder-saved-search", "stoa-sift", NULL, path));
  g_free (path);
  return items;
}

static GList *
get_folder_menu_items (ThunarxMenuProvider *provider, GtkWidget *window, ThunarxFileInfo *folder)
{
  (void) provider;
  (void) window;
  return folder_items (folder);
}

static GList *
get_file_menu_items (ThunarxMenuProvider *provider, GtkWidget *window, GList *files)
{
  (void) provider;
  (void) window;
  if (files == NULL || files->next != NULL)
    return NULL;
  ThunarxFileInfo *info = THUNARX_FILE_INFO (files->data);
  if (thunarx_file_info_is_directory (info))
    return folder_items (info);
  gchar *path = local_path (info);
  if (path == NULL)
    return NULL;
  GList *items = g_list_prepend (NULL, item_new ("Stoa::like", "Rule for Files Like This…",
                                                 "Start a folder rule from this file", "folder-saved-search",
                                                 "stoa-sift", "--like", path));
  g_free (path);
  return items;
}

static void
menu_iface_init (gpointer iface, gpointer data)
{
  (void) data;
  ((ThunarxMenuProviderIface *) iface)->get_file_menu_items = get_file_menu_items;
  ((ThunarxMenuProviderIface *) iface)->get_folder_menu_items = get_folder_menu_items;
}

static void
page_iface_init (gpointer iface, gpointer data)
{
  (void) data;
  ((ThunarxPropertyPageProviderIface *) iface)->get_pages = get_pages;
}

G_MODULE_EXPORT void
thunar_extension_initialize (ThunarxProviderPlugin *plugin)
{
  const GTypeInfo info = { .class_size = sizeof (StoaProviderClass), .instance_size = sizeof (StoaProvider) };
  const GInterfaceInfo menu = { menu_iface_init, NULL, NULL };
  const GInterfaceInfo page = { page_iface_init, NULL, NULL };
  const gchar *mismatch = thunarx_check_version (THUNARX_MAJOR_VERSION, THUNARX_MINOR_VERSION, THUNARX_MICRO_VERSION);

  if (mismatch != NULL)
    {
      g_warning ("thunar-stoa: %s", mismatch);
      return;
    }
  /* Callbacks of an open dialog point into this module: never unload it. */
  thunarx_provider_plugin_set_resident (plugin, TRUE);
  stoa_provider_type = thunarx_provider_plugin_register_type (plugin, G_TYPE_OBJECT, "StoaProvider", &info, 0);
  thunarx_provider_plugin_add_interface (plugin, stoa_provider_type, THUNARX_TYPE_MENU_PROVIDER, &menu);
  thunarx_provider_plugin_add_interface (plugin, stoa_provider_type, THUNARX_TYPE_PROPERTY_PAGE_PROVIDER, &page);
}

G_MODULE_EXPORT void
thunar_extension_shutdown (void)
{
}

G_MODULE_EXPORT void
thunar_extension_list_types (const GType **types, gint *n_types)
{
  *types = &stoa_provider_type;
  *n_types = stoa_provider_type != 0 ? 1 : 0;
}
