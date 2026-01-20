#include <iomanip>
#include "daemon_zmq_server.h"

#include <cerrno>
#include <cstring>

#include "include_base_utils.h"
#include "net/http_server_handlers_map2.h"
#include "storages/portable_storage_template_helper.h"

#include <zmq.h>

using namespace epee;

namespace zano_daemon
{
  zmq_server::zmq_server(currency::core& core, currency::core_rpc_server& rpc_server)
    : m_core(core)
    , m_rpc_server(rpc_server)
  {
  }

  zmq_server::~zmq_server()
  {
    stop();
  }

  bool zmq_server::init(const zmq_server_config& cfg)
  {
    m_cfg = cfg;
    m_enabled = cfg.enabled;
    return true;
  }

  bool zmq_server::start()
  {
    if (!m_enabled)
      return true;
    if (m_running)
      return true;

    m_ctx = zmq_ctx_new();
    if (!m_ctx)
    {
      LOG_ERROR("ZMQ: failed to create context");
      return false;
    }

    m_socket = zmq_socket(m_ctx, ZMQ_ROUTER);
    if (!m_socket)
    {
      LOG_ERROR("ZMQ: failed to create socket");
      zmq_ctx_term(m_ctx);
      m_ctx = nullptr;
      return false;
    }

    int linger = 0;
    zmq_setsockopt(m_socket, ZMQ_LINGER, &linger, sizeof(linger));

    std::string endpoint = "tcp://" + m_cfg.bind_ip + ":" + std::to_string(m_cfg.bind_port);
    if (zmq_bind(m_socket, endpoint.c_str()) != 0)
    {
      LOG_ERROR("ZMQ: bind failed for " << endpoint << " error=" << zmq_strerror(zmq_errno()));
      zmq_close(m_socket);
      zmq_ctx_term(m_ctx);
      m_socket = nullptr;
      m_ctx = nullptr;
      return false;
    }

    m_core.add_blockchain_update_listener(this);

    m_stop = false;
    m_update_pending = false;
    m_running = true;
    m_thread = std::thread(&zmq_server::run_loop, this);
    LOG_PRINT_L0("ZMQ server listening on " << endpoint);
    return true;
  }

  void zmq_server::stop()
  {
    if (!m_enabled)
      return;
    if (!m_running)
      return;

    m_stop = true;
    if (m_ctx)
    {
      zmq_ctx_shutdown(m_ctx);
    }

    if (m_thread.joinable())
      m_thread.join();

    m_core.remove_blockchain_update_listener(this);
    m_running = false;
  }

  void zmq_server::on_blockchain_update()
  {
    m_update_pending = true;
  }

  void zmq_server::run_loop()
  {
    while (!m_stop)
    {
      zmq_pollitem_t items[] = {
        { m_socket, 0, ZMQ_POLLIN, 0 }
      };
      int rc = zmq_poll(items, 1, m_cfg.poll_timeout_ms);
      if (rc < 0)
      {
        if (zmq_errno() == ETERM)
          break;
        continue;
      }

      if (items[0].revents & ZMQ_POLLIN)
      {
        std::vector<std::string> frames;
        for (;;)
        {
          zmq_msg_t msg;
          zmq_msg_init(&msg);
          int size = zmq_msg_recv(&msg, m_socket, 0);
          if (size < 0)
          {
            zmq_msg_close(&msg);
            break;
          }
          frames.emplace_back(static_cast<char*>(zmq_msg_data(&msg)), static_cast<size_t>(size));
          int more = 0;
          size_t more_size = sizeof(more);
          zmq_getsockopt(m_socket, ZMQ_RCVMORE, &more, &more_size);
          zmq_msg_close(&msg);
          if (!more)
            break;
        }
        if (frames.size() >= 2)
        {
          const std::string& identity = frames.front();
          const std::string& payload = frames.back();
          handle_message(identity, payload);
        }
      }

      if (m_update_pending.exchange(false))
      {
        broadcast_block_templates();
      }
    }

    if (m_socket)
    {
      zmq_close(m_socket);
      m_socket = nullptr;
    }
    if (m_ctx)
    {
      zmq_ctx_term(m_ctx);
      m_ctx = nullptr;
    }
  }

  bool zmq_server::handle_message(const std::string& identity, const std::string& payload)
  {
    epee::json_rpc::request<currency::COMMAND_RPC_GETBLOCKTEMPLATE::request> req = AUTO_VAL_INIT(req);
    if (!epee::serialization::load_t_from_json(req, payload))
    {
      std::string body;
      epee::serialization::storage_entry id;
      build_error_response(id, -32700, "Parse error", body);
      return send_json(identity, body);
    }

    if (req.method == "get_block_template" || req.method == "getblocktemplate")
    {
      {
        std::lock_guard<std::mutex> lock(m_clients_lock);
        m_clients[identity].request = req.params;
      }
      std::string body;
      build_block_template_response(req.params, req.id, body);
      return send_json(identity, body);
    }

    std::string body;
    build_error_response(req.id, -32601, "Method not found", body);
    return send_json(identity, body);
  }

  bool zmq_server::send_json(const std::string& identity, const std::string& body)
  {
    if (!m_socket)
      return false;

    zmq_msg_t id_msg;
    zmq_msg_init_size(&id_msg, identity.size());
    if (!identity.empty())
      memcpy(zmq_msg_data(&id_msg), identity.data(), identity.size());
    if (zmq_msg_send(&id_msg, m_socket, ZMQ_SNDMORE) < 0)
    {
      zmq_msg_close(&id_msg);
      return false;
    }
    zmq_msg_close(&id_msg);

    zmq_msg_t empty_msg;
    zmq_msg_init_size(&empty_msg, 0);
    if (zmq_msg_send(&empty_msg, m_socket, ZMQ_SNDMORE) < 0)
    {
      zmq_msg_close(&empty_msg);
      return false;
    }
    zmq_msg_close(&empty_msg);

    zmq_msg_t body_msg;
    zmq_msg_init_size(&body_msg, body.size());
    if (!body.empty())
      memcpy(zmq_msg_data(&body_msg), body.data(), body.size());
    int rc = zmq_msg_send(&body_msg, m_socket, 0);
    zmq_msg_close(&body_msg);
    return rc >= 0;
  }

  bool zmq_server::build_block_template_response(
    const currency::COMMAND_RPC_GETBLOCKTEMPLATE::request& request,
    const epee::serialization::storage_entry& id,
    std::string& body)
  {
    currency::COMMAND_RPC_GETBLOCKTEMPLATE::response res = AUTO_VAL_INIT(res);
    epee::json_rpc::error err = AUTO_VAL_INIT(err);
    currency::core_rpc_server::connection_context cntx = AUTO_VAL_INIT(cntx);
    if (!m_rpc_server.on_getblocktemplate(request, res, err, cntx))
      return build_error_response(id, err.code, err.message, body);

    epee::json_rpc::response<currency::COMMAND_RPC_GETBLOCKTEMPLATE::response, epee::json_rpc::dummy_error> rsp = AUTO_VAL_INIT(rsp);
    rsp.jsonrpc = "2.0";
    rsp.id = id;
    rsp.result = res;
    return epee::serialization::store_t_to_json(rsp, body);
  }

  bool zmq_server::build_error_response(
    const epee::serialization::storage_entry& id,
    int64_t code,
    const std::string& message,
    std::string& body)
  {
    epee::json_rpc::error_response rsp = AUTO_VAL_INIT(rsp);
    rsp.jsonrpc = "2.0";
    rsp.id = id;
    rsp.error.code = code;
    rsp.error.message = message;
    return epee::serialization::store_t_to_json(rsp, body);
  }

  void zmq_server::broadcast_block_templates()
  {
    std::vector<std::pair<std::string, currency::COMMAND_RPC_GETBLOCKTEMPLATE::request>> clients;
    {
      std::lock_guard<std::mutex> lock(m_clients_lock);
      clients.reserve(m_clients.size());
      for (const auto& entry : m_clients)
        clients.emplace_back(entry.first, entry.second.request);
    }

    for (const auto& entry : clients)
    {
      std::string body;
      epee::serialization::storage_entry id;
      build_block_template_response(entry.second, id, body);
      if (!send_json(entry.first, body))
      {
        std::lock_guard<std::mutex> lock(m_clients_lock);
        m_clients.erase(entry.first);
      }
    }
  }
} // namespace zano_daemon
