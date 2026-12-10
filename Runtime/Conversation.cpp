#include "Conversation.hpp"
#include "ggml-cpu.h"
#include "llama.h"

#include <algorithm>
#include <filesystem>
#include <limits>
#include <stdexcept>

namespace turnline {
namespace {

using Tokens = std::vector<llama_token>;
constexpr int32_t batch_capacity = 128;
constexpr int worker_count = 2;

void extend(Tokens &tokens, const Tokens &addition) {
    tokens.insert(tokens.end(), addition.begin(), addition.end());
}

std::string bytes_of(const llama_vocab *vocab, llama_token token) {
    char small[96];
    const int32_t length = llama_token_to_piece(vocab, token, small, sizeof(small), 0, true);
    if (length >= 0) { return std::string(small, length); }
    const auto needed = -length;
    std::string bytes(needed, '\0');
    if (llama_token_to_piece(vocab, token, bytes.data(), needed, 0, true) != needed) {
        throw std::runtime_error("Unable to read the model token.");
    }
    return bytes;
}

Tokens tokenize(const llama_vocab *vocab, std::string_view text, bool protocol) {
    if (text.empty()) { return {}; }
    if (text.size() > size_t(std::numeric_limits<int32_t>::max())) {
        throw std::runtime_error("The message is too long to tokenize.");
    }
    const auto size = static_cast<int32_t>(text.size());
    const auto required = llama_tokenize(vocab, text.data(), size, nullptr, 0, false, protocol);
    if (required >= 0 || required == std::numeric_limits<int32_t>::min()) {
        throw std::runtime_error("Unable to tokenize this message.");
    }
    Tokens result(-required);
    if (llama_tokenize(vocab, text.data(), size, result.data(), result.size(), false, protocol) != -required) {
        throw std::runtime_error("Unable to tokenize this message.");
    }
    return result;
}

} // namespace

struct Conversation::Session {
    std::unique_ptr<llama_model, decltype(&llama_model_free)> model{nullptr, llama_model_free};
    std::unique_ptr<ggml_threadpool, decltype(&ggml_threadpool_free)> pool{nullptr, ggml_threadpool_free};
    std::unique_ptr<llama_context, decltype(&llama_free)> context{nullptr, llama_free};
    std::unique_ptr<llama_batch_ext, decltype(&llama_batch_ext_free)> batch{nullptr, llama_batch_ext_free};
    const llama_vocab *vocab = nullptr;
    Tokens user_open;
    Tokens assistant_open;
    Tokens turn_close;
    Tokens cached;

    bool evaluate(const llama_token *tokens, size_t count, const std::atomic<bool> &stop) {
        while (count != 0) {
            if (stop.load()) { return false; }
            const size_t size = std::min(count, size_t(batch_capacity));
            llama_batch_ext_clear(batch.get());
            for (size_t i = 0; i < size; ++i) {
                const int32_t index = llama_batch_ext_add_token(batch.get(), 0, tokens[i]);
                const auto position = static_cast<llama_pos>(cached.size() + i);
                if (index < 0 || !llama_batch_ext_set_pos(batch.get(), index, &position) ||
                    (i + 1 == count && !llama_batch_ext_set_output_logits(batch.get(), index, true))) {
                    invalidate();
                    throw std::runtime_error("Unable to prepare a model batch.");
                }
            }
            const int32_t status = llama_process(context.get(), LLAMA_PROCESS_TYPE_DECODE, batch.get());
            if (stop.load()) { invalidate(); return false; }
            if (status != 0) { invalidate(); throw std::runtime_error("Local inference failed."); }
            cached.insert(cached.end(), tokens, tokens + size);
            tokens += size;
            count -= size;
        }
        return true;
    }

    void invalidate() {
        llama_memory_clear(llama_get_memory(context.get()), false);
        cached.clear();
    }

    Tokens message_words(std::string_view words) const {
        return tokenize(vocab, words, false);
    }

    Tokens frame(const Turn &turn) const {
        Tokens result = turn.speaker == Turn::Speaker::person ? user_open : assistant_open;
        if (turn.speaker == Turn::Speaker::person || turn.generated_ids.empty()) {
            extend(result, message_words(turn.bytes));
        } else {
            std::string original;
            for (const auto token : turn.generated_ids) {
                if (token < 0 || token >= llama_vocab_n_tokens(vocab) || llama_vocab_is_eog(vocab, token)) {
                    throw std::runtime_error("A saved reply belongs to a different tokenizer.");
                }
                original += bytes_of(vocab, token);
            }
            if (original != turn.bytes) { throw std::runtime_error("A saved reply no longer matches its model tokens."); }
            extend(result, turn.generated_ids);
        }
        extend(result, turn_close);
        return result;
    }
};

Conversation::Conversation(const std::vector<std::string> &parts) : session(std::make_unique<Session>()) {
    if (parts.empty()) { throw std::runtime_error("Choose a GGUF file."); }
    std::vector<const char *> paths;
    uint64_t remaining = model_size_limit;
    for (const auto &part : parts) {
        const auto size = std::filesystem::file_size(part);
        if (size > remaining) { throw std::runtime_error("The combined GGUF files exceed 3.60 GB."); }
        remaining -= size;
        paths.push_back(part.c_str());
    }
    static const bool ready = [] { llama_backend_init(); return true; }();
    (void)ready;
    auto params = llama_model_default_params();
    params.n_gpu_layers = 0;
    params.load_mode = LLAMA_LOAD_MODE_MMAP;
    params.check_tensors = true;
    session->model.reset(paths.size() == 1 ? llama_model_load_from_file(paths.front(), params) :
                         llama_model_load_from_splits(paths.data(), paths.size(), params));
    if (!session->model) { throw std::runtime_error("Unable to load the GGUF. Check the file and all parts."); }

    auto *model = session->model.get();
    session->vocab = llama_model_get_vocab(model);
    char architecture[32]{};
    llama_model_meta_val_str(model, "general.architecture", architecture, sizeof(architecture));
    const char *description = llama_model_chat_template(model, nullptr);
    const std::string_view format = description ? description : "";
    if (std::string_view(architecture) != "qwen2" || llama_model_has_encoder(model) || !llama_model_has_decoder(model) ||
        llama_vocab_type(session->vocab) != LLAMA_VOCAB_TYPE_BPE || format.find("<|im_start|>") == format.npos ||
        format.find("<|im_end|>") == format.npos) {
        throw std::runtime_error("Choose a Qwen2 or Qwen2.5 Instruct GGUF with its ChatML conversation format.");
    }
    const auto start = tokenize(session->vocab, "<|im_start|>", true);
    const auto end = tokenize(session->vocab, "<|im_end|>", true);
    if (start.size() != 1 || end.size() != 1 || !llama_vocab_is_control(session->vocab, start.front()) ||
        !llama_vocab_is_eog(session->vocab, end.front())) {
        throw std::runtime_error("The GGUF does not supply usable conversation controls.");
    }
    session->user_open = start;
    extend(session->user_open, tokenize(session->vocab, "user\n", false));
    session->assistant_open = start;
    extend(session->assistant_open, tokenize(session->vocab, "assistant\n", false));
    session->turn_close = end;
    extend(session->turn_close, tokenize(session->vocab, "\n", false));

    auto context = llama_context_default_params();
    context.n_ctx = 0; // Use the model-declared context capacity.
    context.n_batch = batch_capacity;
    context.n_ubatch = batch_capacity;
    context.n_threads = worker_count;
    context.n_threads_batch = worker_count;
    session->context.reset(llama_init_from_model(model, context));
    if (!session->context || llama_n_ctx_seq(session->context.get()) == 0 || !llama_get_memory(session->context.get())) {
        throw std::runtime_error("The model context could not be allocated.");
    }
    auto workers = ggml_threadpool_params_default(worker_count);
    workers.poll = 0;
    session->pool.reset(ggml_threadpool_new(&workers));
    session->batch.reset(llama_batch_ext_init(session->context.get()));
    if (!session->pool || !session->batch) { throw std::runtime_error("The inference workers could not be allocated."); }
    llama_attach_threadpool(session->context.get(), session->pool.get(), nullptr);
}

Conversation::~Conversation() = default;

Reply Conversation::send(const std::vector<Turn> &past, std::string_view words, std::atomic<bool> &stop,
                         const std::function<void()> &accepted, const std::function<void(std::string_view)> &stream) {
    Reply reply;
    if (stop.load() || words.empty()) { return reply; }
    Tokens current = session->frame({Turn::Speaker::person, std::string(words), {}});
    extend(current, session->assistant_open);
    const size_t capacity = llama_n_ctx_seq(session->context.get());
    Tokens prompt;
    for (const auto &turn : past) {
        if (stop.load()) { return reply; }
        auto framed = session->frame(turn);
        if (framed.size() >= capacity - prompt.size()) {
            throw std::runtime_error("The conversation fills the model context. No messages were removed. Start a new chat to continue.");
        }
        extend(prompt, framed);
    }
    if (current.size() >= capacity - prompt.size()) {
        throw std::runtime_error("The message and conversation exceed the model context. Your draft is unchanged; no messages were removed.");
    }
    extend(prompt, current);

    auto *context = session->context.get();
    struct ResetAbort {
        llama_context *context;
        ~ResetAbort() { llama_set_abort_callback(context, nullptr, nullptr); }
    } reset{context};
    llama_set_abort_callback(context, [](void *flag) { return static_cast<std::atomic<bool> *>(flag)->load(); }, &stop);
    if (session->cached.size() > prompt.size() ||
        !std::equal(session->cached.begin(), session->cached.end(), prompt.begin())) {
        session->invalidate();
    }
    const size_t existing = session->cached.size();
    if (!session->evaluate(prompt.data() + existing, prompt.size() - existing, stop) || stop.load()) { return reply; }

    const std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)> sampler(
        llama_sampler_chain_init(llama_sampler_chain_default_params()), llama_sampler_free);
    if (!sampler) { throw std::runtime_error("Unable to initialize the reply sampler."); }
    llama_sampler_chain_add(sampler.get(), llama_sampler_init_top_p(0.9f, 1));
    llama_sampler_chain_add(sampler.get(), llama_sampler_init_temp(0.7f));
    llama_sampler_chain_add(sampler.get(), llama_sampler_init_dist(LLAMA_DEFAULT_SEED));
    accepted();

    const size_t limit = capacity - prompt.size();
    for (size_t i = 0; i < limit; ++i) {
        if (stop.load()) { return reply; }
        const llama_token token = llama_sampler_sample(sampler.get(), context, -1);
        if (llama_vocab_is_eog(session->vocab, token)) {
            reply.finish = Finish::model_end;
            return reply;
        }
        const auto bytes = bytes_of(session->vocab, token);
        reply.turn.generated_ids.push_back(token);
        reply.turn.bytes += bytes;
        stream(bytes);
        if (stop.load()) { return reply; }
        if (i + 1 < limit && !session->evaluate(&token, 1, stop)) { return reply; }
    }
    reply.finish = Finish::limit;
    return reply;
}

} // namespace turnline
