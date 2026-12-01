import os
from ollama import Client

def ask_llm(prompt: str) -> str:
    host = os.getenv("OLLAMA_URL") or os.getenv("OLLAMA_HOST") or "http://localhost:11434"
    model = os.getenv("OLLAMA_MODEL", "qwen2.5:3b")
    client = Client(host=host)
    response = client.chat(
        model=model,
        messages=[{"role": "user", "content": prompt}],
    )
    res = response['message']['content'].strip()
    return res