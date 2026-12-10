#pragma once

#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <string_view>
#include <vector>

namespace turnline {

constexpr uint64_t model_size_limit = 3'600'000'000;

struct Turn {
    enum class Speaker { person, assistant };
    Speaker speaker;
    std::string bytes;
    std::vector<int32_t> generated_ids;
};

enum class Finish { model_end, stopped, limit };

struct Reply {
    Finish finish = Finish::stopped;
    Turn turn{Turn::Speaker::assistant, {}, {}};
};

class Conversation {
public:
    explicit Conversation(const std::vector<std::string> &parts);
    ~Conversation();
    Conversation(const Conversation &) = delete;
    Conversation &operator=(const Conversation &) = delete;

    Reply send(const std::vector<Turn> &past, std::string_view words, std::atomic<bool> &stop,
               const std::function<void()> &accepted, const std::function<void(std::string_view)> &stream);

private:
    struct Session;
    std::unique_ptr<Session> session;
};

} // namespace turnline
