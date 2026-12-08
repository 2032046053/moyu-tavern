from functools import lru_cache
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    app_name: str = "Moyu Tavern API"
    app_version: str = "0.2.0"
    database_url: str = "sqlite:///./data/tavern.db"
    upload_dir: str = "./data/uploads"
    android_release_dir: str = "./data/android-releases"

    # JWT 安全配置（生产部署务必在 .env 中修改 jwt_secret）
    jwt_secret: str = "moyu-tavern-dev-secret-please-override-in-prod-2026"
    jwt_algorithm: str = "HS256"
    jwt_expire_minutes: int = 60 * 24 * 30  # 移动端默认保持 30 天登录态

    # 馆长管理员邮箱（注册该邮箱自动获得公共书库管理权限）
    admin_email: str = "admin@moyubooks.icu"

    # 全局默认大模型渠道（兼容所有 OpenAI 格式接口：DeepSeek / SiliconFlow / NewAPI / OpenAI 等）
    llm_base_url: str = "https://api.openai.com/v1"
    llm_api_key: str = ""
    llm_model: str = "gpt-4o-mini"
    llm_max_context_chars: int = 24000

    # 语音识别 ASR 配置（兼容 OpenAI /v1/audio/transcriptions，如硅基流动 FunAudioLLM/SenseVoiceSmall）
    asr_base_url: str = ""
    asr_api_key: str = ""
    asr_model: str = "FunAudioLLM/SenseVoiceSmall"

    cors_origins: str = "*"

    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        extra="ignore",
    )


@lru_cache
def get_settings() -> Settings:
    return Settings()
