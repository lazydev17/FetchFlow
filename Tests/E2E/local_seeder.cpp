// Test-only local-loopback libtorrent seeder used by the release E2E suite.
#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/peer_class.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/session_params.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_status.hpp>

#include <atomic>
#include <chrono>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <memory>
#include <string>
#include <thread>
#include <vector>

using namespace lt;

static std::atomic<bool> g_stop{false};

static void handle_signal(int) {
    g_stop = true;
}

int main(int argc, char **argv) {
    if (argc < 5) {
        std::fprintf(stderr,
                     "usage: local_seeder <torrent> <save-dir> <listen-port> <ready-file> [upload-bytes-per-sec]\n");
        return 2;
    }

    const std::string torrent_path = argv[1];
    const std::string save_path = argv[2];
    const int port = std::atoi(argv[3]);
    const std::string ready_path = argv[4];
    const int upload_rate = argc > 5 ? std::atoi(argv[5]) : 0;

    std::signal(SIGTERM, handle_signal);
    std::signal(SIGINT, handle_signal);

    settings_pack settings;
    settings.set_str(settings_pack::listen_interfaces, "127.0.0.1:" + std::to_string(port));
    settings.set_str(settings_pack::outgoing_interfaces, "127.0.0.1");
    settings.set_bool(settings_pack::enable_dht, false);
    settings.set_bool(settings_pack::enable_lsd, false);
    settings.set_bool(settings_pack::enable_upnp, false);
    settings.set_bool(settings_pack::enable_natpmp, false);
    settings.set_bool(settings_pack::allow_multiple_connections_per_ip, true);
    settings.set_int(settings_pack::alert_mask,
                     alert_category::status | alert_category::error | alert_category::storage |
                     alert_category::connect);
    if (upload_rate > 0) {
        settings.set_int(settings_pack::upload_rate_limit, upload_rate);
    }

    session_params params(settings);
    session ses(params);
    if (upload_rate > 0) {
        // Session-global limits do not apply to local-network peers by default.
        peer_class_info local_class = ses.get_peer_class(session::local_peer_class_id);
        local_class.upload_limit = upload_rate;
        ses.set_peer_class(session::local_peer_class_id, local_class);
    }

    std::shared_ptr<torrent_info> ti;
    try {
        ti = std::make_shared<torrent_info>(torrent_path);
    } catch (std::exception const &error) {
        std::fprintf(stderr, "failed to load torrent %s: %s\n", torrent_path.c_str(), error.what());
        return 1;
    }

    add_torrent_params atp;
    atp.ti = ti;
    atp.save_path = save_path;
    torrent_handle handle = ses.add_torrent(atp);

    for (int attempt = 0; attempt < 300 && !g_stop; ++attempt) {
        std::this_thread::sleep_for(std::chrono::milliseconds(100));
        torrent_status status = handle.status();
        const bool seeding = status.is_seeding || status.state == torrent_status::seeding ||
                             status.state == torrent_status::finished;
        if (!seeding) {
            continue;
        }

        std::ofstream ready(ready_path, std::ios::binary);
        ready << "READY\n";
        ready.close();
        std::printf("READY port=%d\n", port);
        std::fflush(stdout);

        while (!g_stop) {
            std::vector<alert*> alerts;
            ses.pop_alerts(&alerts);
            for (auto const* event : alerts) {
                std::fprintf(stdout, "%lld %s\n",
                             static_cast<long long>(std::chrono::duration_cast<std::chrono::milliseconds>(
                                 std::chrono::steady_clock::now().time_since_epoch()).count()),
                             event->message().c_str());
            }
            std::fflush(stdout);
            std::this_thread::sleep_for(std::chrono::milliseconds(100));
        }
        ses.abort();
        return 0;
    }

    std::fprintf(stderr, "seeder failed to reach seeding state\n");
    return 1;
}
