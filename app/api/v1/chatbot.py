import os
import sys
import logging
import asyncio
from typing import Optional
from fastapi import APIRouter, HTTPException, status, Depends
from pydantic import BaseModel, Field

from app.api.v1.auth import get_current_user
from app.models.user import User

logger = logging.getLogger(__name__)

router = APIRouter()

def find_rag_dir() -> str:
    """
    Robustly locate the RAG_pipeline directory across different deployment environments
    (Local, Docker, Azure App Service, /tmp deployment folders).
    """
    # 1. Search upwards from current file location
    curr = os.path.abspath(__file__)
    for _ in range(6):
        curr = os.path.dirname(curr)
        candidate = os.path.join(curr, "RAG_pipeline")
        if os.path.isdir(candidate):
            return candidate

    # 2. Check relative to current working directory
    cwd_candidate = os.path.join(os.getcwd(), "RAG_pipeline")
    if os.path.isdir(cwd_candidate):
        return cwd_candidate

    # 3. Check well-known Azure / Docker paths
    known_paths = [
        "/app/RAG_pipeline",
        "/home/site/wwwroot/RAG_pipeline",
        os.path.join(os.getcwd()),
    ]
    for kp in known_paths:
        if os.path.isdir(kp) and (os.path.exists(os.path.join(kp, "faiss_index")) or os.path.exists(os.path.join(kp, "All_Law_Books"))):
            return kp

    raise FileNotFoundError("مجلد RAG_pipeline غير موجود في المسار المحدد (RAG_pipeline directory not found).")


_rag_pipeline = None

def get_rag_instance():
    """
    Lazy singleton initialization of RAG DataPipeline with correct relative CWD context.
    """
    global _rag_pipeline
    if _rag_pipeline is None:
        rag_dir = find_rag_dir()
        logger.info(f"Initializing RAG DataPipeline from {rag_dir}...")
        if rag_dir not in sys.path:
            sys.path.insert(0, rag_dir)

        orig_cwd = os.getcwd()
        try:
            os.chdir(rag_dir)
            from Data_Indexing.pipeline_DataLoad import DataPipeline
            law_books_path = os.path.join(rag_dir, "All_Law_Books")
            _rag_pipeline = DataPipeline(pdf_path=law_books_path, verbose=False)
            logger.info("✓ RAG DataPipeline initialized successfully.")
        except Exception as e:
            logger.error(f"Failed to initialize RAG DataPipeline: {e}", exc_info=True)
            raise e
        finally:
            os.chdir(orig_cwd)
    return _rag_pipeline


async def warmup_rag_pipeline():
    """
    Preload the embedding model and FAISS index once at server startup,
    off the event loop, so the first citizen query doesn't pay for it.
    """
    try:
        await asyncio.to_thread(get_rag_instance)
    except Exception as e:
        logger.error(f"RAG warmup failed, will retry lazily on first chat request: {e}", exc_info=True)


class ChatRequest(BaseModel):
    query: str = Field(..., min_length=1, description="The legal question asked by the citizen")

class ChatResponse(BaseModel):
    answer: str
    status: str = "success"


@router.post("/chat", response_model=ChatResponse, status_code=status.HTTP_200_OK)
async def legal_chatbot_query(
    request: ChatRequest,
    current_user: User = Depends(get_current_user)
):
    """
    Legal Chatbot Endpoint - CITIZEN ROLE ONLY.
    Queries Egyptian law books using RAG pipeline and returns legal advisory context.
    """
    # Strict role verification: Citizen only
    user_role = getattr(current_user, 'role', '').lower()
    if user_role != 'citizen':
        logger.warning(f"Unauthorized Chatbot access attempt by user {current_user.userId} with role '{user_role}'")
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="المستشار القانوني متاح فقط لحسابات المواطنين (The Legal Chatbot is only available for Citizens)."
        )

    logger.info(f"Chatbot query from Citizen {current_user.userId}: '{request.query[:50]}...'")

    try:
        # RAG pipeline is warmed up at server startup (see app.main lifespan);
        # this call just returns the already-loaded singleton.
        pipeline = get_rag_instance()
        answer = await asyncio.to_thread(pipeline.llm_response, request.query)
        return ChatResponse(answer=answer, status="success")
    except Exception as e:
        logger.error(f"Error executing Chatbot query: {str(e)}", exc_info=True)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail=f"حدث خطأ أثناء معالجة الاستشارة القانونية: {str(e)}"
        )
