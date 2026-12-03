"""Крошечные модели GGUF со случайными весами для тестов движка (`LLMChatEngineTests`).

Три вида памяти, с которыми движок работает по-разному:
  plain.gguf   — обычный кэш (llama): откатывается на любое место;
  window.gguf  — скользящее окно (gemma3): помнит только последние токены;
  hybrid.gguf  — рекуррентные слои и голова MTP (qwen35): назад не откатывается.

Скачивать ничего не нужно, зависимостей нет: python3 make_models.py <папка>.
"""
import array
import os
import random
import struct
import sys

U32, I32, F32, BOOL, STRING, ARRAY, U64 = 4, 5, 6, 7, 8, 9, 10
ALIGN = 32


def text(value):
    raw = value.encode("utf-8")
    return struct.pack("<Q", len(raw)) + raw


def scalar(kind, value):
    if kind == STRING:
        return text(value)
    return struct.pack({U32: "<I", I32: "<i", F32: "<f", BOOL: "<?", U64: "<Q"}[kind], value)


def pack(kind, value):
    if isinstance(value, list):
        return struct.pack("<I", ARRAY) + struct.pack("<I", kind) + struct.pack("<Q", len(value)) + b"".join(
            scalar(kind, item) for item in value)
    return struct.pack("<I", kind) + scalar(kind, value)


class Model:
    def __init__(self, seed):
        self.random = random.Random(seed)
        self.pairs = []
        self.tensors = []

    def put(self, key, kind, value):
        self.pairs.append(text(key) + pack(kind, value))

    def add(self, name, dims, spread=0.25, fill=None):
        count = 1
        for size in dims:
            count *= size
        values = array.array("f", [fill] * count) if fill is not None else array.array(
            "f", (self.random.gauss(0, spread) for _ in range(count)))
        self.tensors.append((name, dims, values.tobytes()))

    def norm(self, name, size):
        self.add(name, [size], fill=1.0)

    def output(self, embd, vocab):
        """Выходной слой: модель пишет только буквы — служебные и байтовые токены выбраны быть не могут,
        поэтому ответ не кончается сам и каждый токен сразу виден текстом."""
        values = array.array("f", (0.0 if token < LETTERS else self.random.gauss(0, 0.25)
                                   for token in range(vocab) for _ in range(embd)))
        self.tensors.append(("output.weight", [embd, vocab], values.tobytes()))

    def save(self, path):
        infos, data, offset = [], [], 0
        for name, dims, raw in self.tensors:
            infos.append(text(name) + struct.pack("<I", len(dims)) + b"".join(struct.pack("<Q", d) for d in dims)
                         + struct.pack("<I", 0) + struct.pack("<Q", offset))
            padded = raw + b"\0" * (-len(raw) % ALIGN)
            data.append(padded)
            offset += len(padded)
        head = b"GGUF" + struct.pack("<IQQ", 3, len(self.tensors), len(self.pairs)) + b"".join(self.pairs) + b"".join(infos)
        head += b"\0" * (-len(head) % ALIGN)
        with open(path, "wb") as file:
            file.write(head + b"".join(data))


# Сколько токенов словаря стоят перед буквами: 5 служебных и 256 байтовых.
LETTERS = 261

CHATML = ("{% for message in messages %}{{'<|im_start|>' + message['role'] + '\n' + message['content'] + '<|im_end|>' "
          "+ '\n'}}{% endfor %}{% if add_generation_prompt %}{{ '<|im_start|>assistant\n' }}{% endif %}")


def vocabulary(model, thinking=False):
    """Словарь SPM: служебные, 256 байтовых токенов и буквы."""
    tokens = ["<unk>", "<s>", "</s>", "<|im_start|>", "<|im_end|>"]
    types = [2, 3, 3, 3, 3]
    for byte in range(256):
        tokens.append("<0x%02X>" % byte)
        types.append(6)
    letters = "▁etaoinshrdlucmfwypvbgkjqxz0123456789.,!?-"
    for letter in letters:
        tokens.append(letter)
        types.append(1)
    model.put("tokenizer.ggml.model", STRING, "llama")
    model.put("tokenizer.ggml.tokens", STRING, tokens)
    model.put("tokenizer.ggml.scores", F32, [0.0] * LETTERS + [-float(i) for i in range(len(letters))])
    model.put("tokenizer.ggml.token_type", I32, types)
    model.put("tokenizer.ggml.bos_token_id", U32, 1)
    model.put("tokenizer.ggml.eos_token_id", U32, 4)
    model.put("tokenizer.ggml.unknown_token_id", U32, 0)
    model.put("tokenizer.ggml.add_bos_token", BOOL, False)
    template = CHATML
    if thinking:
        template = "{%- if enable_thinking %}<think>{% endif %}" + template
    model.put("tokenizer.chat_template", STRING, template)
    return len(tokens)


def common(model, arch, *, layers, embd, ff, heads, kv_heads, head, context=4096):
    model.put("general.architecture", STRING, arch)
    model.put("general.name", STRING, "tiny " + arch)
    for key, value in (("context_length", context), ("embedding_length", embd), ("block_count", layers),
                       ("feed_forward_length", ff), ("attention.head_count", heads),
                       ("attention.head_count_kv", kv_heads), ("attention.key_length", head),
                       ("attention.value_length", head), ("rope.dimension_count", head)):
        model.put(arch + "." + key, U32, value)
    model.put(arch + ".attention.layer_norm_rms_epsilon", F32, 1e-5)
    model.put(arch + ".rope.freq_base", F32, 10000.0)


def feed_forward(model, prefix, embd, ff):
    model.add(prefix + "ffn_gate.weight", [embd, ff])
    model.add(prefix + "ffn_down.weight", [ff, embd])
    model.add(prefix + "ffn_up.weight", [embd, ff])


def plain():
    model = Model(1)
    embd, ff, heads, head, layers = 64, 128, 4, 32, 3
    common(model, "llama", layers=layers, embd=embd, ff=ff, heads=heads, kv_heads=2, head=head)
    vocab = vocabulary(model)
    model.put("llama.vocab_size", U32, vocab)
    model.add("token_embd.weight", [embd, vocab])
    model.norm("output_norm.weight", embd)
    model.output(embd, vocab)
    for index in range(layers):
        prefix = "blk.%d." % index
        model.norm(prefix + "attn_norm.weight", embd)
        model.add(prefix + "attn_q.weight", [embd, heads * head])
        model.add(prefix + "attn_k.weight", [embd, 2 * head])
        model.add(prefix + "attn_v.weight", [embd, 2 * head])
        model.add(prefix + "attn_output.weight", [heads * head, embd])
        model.norm(prefix + "ffn_norm.weight", embd)
        feed_forward(model, prefix, embd, ff)
    return model


def window():
    model = Model(2)
    embd, ff, heads, head, layers = 64, 128, 2, 32, 6
    common(model, "gemma3", layers=layers, embd=embd, ff=ff, heads=heads, kv_heads=1, head=head)
    model.put("gemma3.attention.sliding_window", U32, 64)
    vocab = vocabulary(model)
    model.add("token_embd.weight", [embd, vocab])
    model.norm("output_norm.weight", embd)
    model.output(embd, vocab)
    for index in range(layers):
        prefix = "blk.%d." % index
        model.norm(prefix + "attn_norm.weight", embd)
        model.add(prefix + "attn_q.weight", [embd, heads * head])
        model.add(prefix + "attn_k.weight", [embd, head])
        model.add(prefix + "attn_v.weight", [embd, head])
        model.add(prefix + "attn_output.weight", [heads * head, embd])
        for name in ("post_attention_norm", "ffn_norm", "post_ffw_norm"):
            model.norm(prefix + name + ".weight", embd)
        for name in ("attn_q_norm", "attn_k_norm"):
            model.norm(prefix + name + ".weight", head)
        feed_forward(model, prefix, embd, ff)
    return model


def hybrid():
    model = Model(3)
    embd, ff, heads, head, trunk = 64, 128, 2, 32, 4
    common(model, "qwen35", layers=trunk + 1, embd=embd, ff=ff, heads=heads, kv_heads=2, head=head)
    model.put("qwen35.nextn_predict_layers", U32, 1)
    model.put("qwen35.rope.dimension_sections", I32, [6, 5, 5, 0])
    model.put("qwen35.full_attention_interval", U32, 4)
    state, v_heads, k_heads, kernel = 16, 4, 4, 4
    inner = state * v_heads
    for key, value in (("conv_kernel", kernel), ("inner_size", inner), ("state_size", state),
                       ("time_step_rank", v_heads), ("group_count", k_heads)):
        model.put("qwen35.ssm." + key, U32, value)
    vocab = vocabulary(model, thinking=True)
    model.add("token_embd.weight", [embd, vocab])
    model.norm("output_norm.weight", embd)
    model.output(embd, vocab)
    key_dim = state * k_heads
    for index in range(trunk + 1):
        prefix = "blk.%d." % index
        model.norm(prefix + "attn_norm.weight", embd)
        model.norm(prefix + "post_attention_norm.weight", embd)
        if index == trunk or (index + 1) % 4 == 0:
            model.add(prefix + "attn_q.weight", [embd, heads * head * 2])
            model.add(prefix + "attn_k.weight", [embd, 2 * head])
            model.add(prefix + "attn_v.weight", [embd, 2 * head])
            model.add(prefix + "attn_output.weight", [heads * head, embd])
            model.norm(prefix + "attn_q_norm.weight", head)
            model.norm(prefix + "attn_k_norm.weight", head)
        else:
            model.add(prefix + "attn_qkv.weight", [embd, key_dim * 2 + inner])
            model.add(prefix + "attn_gate.weight", [embd, inner])
            model.add(prefix + "ssm_conv1d.weight", [kernel, key_dim * 2 + inner])
            model.add(prefix + "ssm_dt.bias", [v_heads])
            # Затухание памяти: в файле лежит −exp(A). Плюс вместо минуса — память растёт, и через сотню токенов все числа — NaN.
            model.add(prefix + "ssm_a", [v_heads], fill=-0.5)
            model.add(prefix + "ssm_beta.weight", [embd, v_heads])
            model.add(prefix + "ssm_alpha.weight", [embd, v_heads])
            model.norm(prefix + "ssm_norm.weight", state)
            model.add(prefix + "ssm_out.weight", [inner, embd])
        feed_forward(model, prefix, embd, ff)
        if index == trunk:
            model.add(prefix + "nextn.eh_proj.weight", [2 * embd, embd])
            model.norm(prefix + "nextn.enorm.weight", embd)
            model.norm(prefix + "nextn.hnorm.weight", embd)
    return model


if __name__ == "__main__":
    folder = sys.argv[1] if len(sys.argv) > 1 else "."
    os.makedirs(folder, exist_ok=True)
    for name, build in (("plain", plain), ("window", window), ("hybrid", hybrid)):
        path = os.path.join(folder, name + ".gguf")
        build().save(path)
        print(path, os.path.getsize(path))
