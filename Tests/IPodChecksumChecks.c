#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <glib.h>
#include "itdb.h"
#include "ipod-api.h"

static Itdb_Track *add_track(Itdb_iTunesDB *db, const char *title, const char *path)
{
    Itdb_Track *track = itdb_track_new();
    track->title = g_strdup(title);
    track->ipod_path = g_strdup(path);
    track->transferred = TRUE;
    itdb_track_add(db, track, -1);
    itdb_playlist_add_track(itdb_playlist_mpl(db), track, -1);
    return track;
}

static void write_byte(const char *path, long offset, unsigned char byte)
{
    FILE *file = fopen(path, "r+b");
    assert(file && fseek(file, offset, SEEK_SET) == 0);
    assert(fputc(byte, file) != EOF && fclose(file) == 0);
}

int main(int argc, char **argv)
{
    assert(argc == 2);
    const char *mount = argv[1];
    GError *error = NULL;
    assert(itdb_init_ipod(mount, "M9586", "Fixture Photo", &error));
    Itdb_iTunesDB *db = itdb_parse(mount, &error);
    assert(db);
    add_track(db, "Remove", ":iPod_Control:Music:F00:old.m4a");
    Itdb_Track *kept = add_track(db, "Keep", ":iPod_Control:Music:F00:keep.m4a");
    Itdb_Playlist *playlist = itdb_playlist_new("Ordered", FALSE);
    itdb_playlist_add(db, playlist, -1);
    itdb_playlist_add_track(playlist, kept, -1);
    assert(itdb_write(db, &error));
    itdb_free(db);

    char *directory = itdb_get_device_dir(mount);
    char *extended = g_build_filename(directory, "SysInfoExtended", NULL);
    char *sysinfo = g_build_filename(directory, "SysInfo", NULL);
    assert(g_file_set_contents(extended,
        "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict>"
        "<key>DBVersion</key><integer>19</integer>"
        "<key>SQLiteDB</key><false/></dict></plist>", -1, &error));

    IPodDB *handle = ipod_open_read_only(mount, NULL);
    assert(handle && ipod_get_track_count(handle) == 2);
    assert(ipod_check_database_write(handle).success);
    ipod_close(handle);

    db = itdb_parse(mount, &error);
    assert(db);
    Itdb_Track *old = db->tracks->data;
    kept = db->tracks->next->data;
    playlist = itdb_playlist_by_name(db, "Ordered");
    itdb_playlist_remove_track(itdb_playlist_mpl(db), old);
    itdb_track_remove(old);
    Itdb_Track *added = add_track(db, "Add", ":iPod_Control:Music:F00:new.m4a");
    itdb_playlist_add_track(playlist, added, 0);
    assert(itdb_write(db, &error));
    itdb_free(db);

    db = itdb_parse_read_only(mount, &error);
    assert(db && g_list_length(db->tracks) == 2);
    playlist = itdb_playlist_by_name(db, "Ordered");
    assert(g_list_length(playlist->members) == 2);
    assert(strcmp(((Itdb_Track *)playlist->members->data)->title, "Add") == 0);
    assert(strcmp(((Itdb_Track *)playlist->members->next->data)->title, "Keep") == 0);
    itdb_free(db);

    char *path = itdb_get_itunesdb_path(mount);
    handle = ipod_open_read_only(mount, NULL);
    assert(handle);
    write_byte(path, 0x30, 2);
    gchar *before = NULL, *after = NULL;
    gsize before_len, after_len;
    assert(g_file_get_contents(path, &before, &before_len, &error));
    IPodResult rejected = ipod_check_database_write(handle);
    assert(!rejected.success && strstr(rejected.error, "Unsupported checksum type"));
    ipod_free_string(rejected.error);
    IPodResult save = ipod_save(handle);
    assert(!save.success);
    ipod_free_string(save.error);
    assert(g_file_get_contents(path, &after, &after_len, &error));
    assert(before_len == after_len && memcmp(before, after, before_len) == 0);
    g_free(before);
    g_free(after);
    write_byte(path, 0x30, 0);
    ipod_close(handle);

    /* The same header on a different generation cannot grant permission. */
    assert(g_file_set_contents(sysinfo, "ModelNumStr: M8513\n", -1, &error));
    handle = ipod_open_read_only(mount, NULL);
    assert(handle);
    rejected = ipod_check_database_write(handle);
    assert(!rejected.success);
    ipod_free_string(rejected.error);
    ipod_close(handle);

    /* A model that already uses Hash58 still signs and can be reopened. */
    assert(g_file_set_contents(sysinfo,
        "ModelNumStr: MB029\nFirewireGuid: 000A270000000001\n", -1, &error));
    assert(g_file_set_contents(extended,
        "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict>"
        "<key>DBVersion</key><integer>3</integer>"
        "<key>FireWireGUID</key><string>000A270000000001</string>"
        "<key>SQLiteDB</key><false/></dict></plist>", -1, &error));
    handle = ipod_open_read_only(mount, NULL);
    assert(handle && ipod_check_database_write(handle).success);
    assert(ipod_save(handle).success);
    ipod_close(handle);
    FILE *file = fopen(path, "rb");
    assert(file && fseek(file, 0x30, SEEK_SET) == 0 && fgetc(file) == 1);
    fclose(file);

    assert(g_file_set_contents(path, "corrupt", -1, &error));
    char *read_error = NULL;
    assert(!ipod_open_read_only(mount, &read_error) && read_error);
    ipod_free_string(read_error);

    g_free(path);
    g_free(directory);
    g_free(extended);
    g_free(sysinfo);
    puts("iPod checksum fixture checks passed");
    return 0;
}
