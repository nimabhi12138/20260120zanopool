#pragma once

#include <atomic>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#include "currency_core/currency_core.h"
#include "rpc/core_rpc_server.h"
#include "rpc/core_rpc_server_commands_defs.h"
#include "storages/portable_storage_base.h"

namespace zano_daemon
{
  struct zmq_server_config
  {
    bool enabled = false;
    std::string bind_ip = "127.0.0.1";
    uint16_t bind_port = 39995;
    int poll_timeout_ms = 200;
  };

  class zmq_server : public currency::i_blockchain_update_listener
  {
  public:
    zmq_server(currency::core& core, currency::core_rpc_server& rpc_server);
    ~zmq_server();

    bool init(const zmq_server_config& cfg);
    bool start();
    void stop();

    bool is_enabled() const { return m_enabled; }
    bool is_running() const { return m_running; }

    void on_blockchain_update() override;

  private:
    struct client_entry
    {
      currency::COMMAND_RPC_GETBLOCKTEMPLATE::request request;
    };

    void run_loop();
    bool handle_message(const std::string& identity, const std::string& payload);
    bool send_json(const std::string& identity, const std::string& body);
    void broadcast_block_templates();

    bool build_block_template_response(
      const currency::COMMAND_RPC_GETBLOCKTEMPLATE::request& request,
      const epee::serialization::storage_entry& id,
      std::string& body);
    bool build_error_response(
      const epee::serialization::storage_entry& id,
      int64_t code,
      const std::string& message,
      std::string& body);

    currency::core& m_core;
    currency::core_rpc_server& m_rpc_server;
    zmq_server_config m_cfg;

    std::atomic<bool> m_stop{false};
    std::atomic<bool> m_running{false};
    std::atomic<bool> m_update_pending{false};
    bool m_enabled = false;

    void* m_ctx = nullptr;
    void* m_socket = nullptr;
    std::thread m_thread;

    std::mutex m_clients_lock;
    std::unordered_map<std::string, client_entry> m_clients;
  };
} // namespace zano_daemon
