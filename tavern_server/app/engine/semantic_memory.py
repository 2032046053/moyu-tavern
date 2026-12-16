import logging
import os
from functools import lru_cache
from pathlib import Path


@lru_cache(maxsize=1)
def _encoder(directory):
    import onnxruntime as ort
    from tokenizers import Tokenizer

    root = Path(directory)
    tokenizer = Tokenizer.from_file(str(root / "tokenizer.json"))
    tokenizer.enable_truncation(max_length=128)
    tokenizer.enable_padding(pad_id=1, pad_token="<pad>")
    options = ort.SessionOptions()
    options.intra_op_num_threads = 2
    model = ort.InferenceSession(str(root / "model.onnx"), sess_options=options,
                                 providers=["CPUExecutionProvider"])
    return tokenizer, model


def rank_semantic_with_scores(query, texts):
    """用本机模型计算句向量并返回 (索引, 相似度) 列表，缺少模型时返回空列表。"""
    directory = os.environ.get("TAVERN_EMBEDDING_DIR")
    if not directory or not query or not texts:
        return []
    try:
        import numpy as np
        tokenizer, model = _encoder(directory)

        def encode(batch):
            encoded = tokenizer.encode_batch(batch)
            ids = np.asarray([s.ids for s in encoded], dtype=np.int64)
            mask = np.asarray([s.attention_mask for s in encoded], dtype=np.int64)
            hidden = model.run(None, {"input_ids": ids, "attention_mask": mask,
                                      "token_type_ids": np.zeros_like(ids)})[0]
            pooled = (hidden * mask[:, :, None]).sum(axis=1) / mask.sum(axis=1)[:, None]
            return pooled / np.maximum(np.linalg.norm(pooled, axis=1, keepdims=True), 1e-9)

        vector = encode([query])[0]
        scores = []
        for offset in range(0, len(texts), 16):
            scores.extend(encode(texts[offset:offset + 16]) @ vector)
        order = np.argsort(scores)[::-1]
        selected = [(int(i), round(float(scores[i]), 3)) for i in order if scores[i] >= 0.45][:3]
        if not selected and len(order) > 1 and scores[order[0]] >= 0.30 and scores[order[0]] - scores[order[1]] >= 0.12:
            selected.append((int(order[0]), round(float(scores[order[0]]), 3)))
        return selected
    except Exception as exc:
        logging.getLogger(__name__).warning("语义召回不可用：%s", type(exc).__name__)
        return []


def rank_semantic(query, texts):
    """用本机模型计算句向量，缺少模型时沿用原有关键词召回。"""
    return [idx for idx, _ in rank_semantic_with_scores(query, texts)]
