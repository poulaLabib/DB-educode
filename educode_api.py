"""
EduCode VR — Database REST API
Runs on your DigitalOcean server alongside the ML API.
FastAPI + asyncpg for high-performance async PostgreSQL access.

Endpoints:
  /db/health                          GET    — DB health check
  /db/users/register                  POST   — Register new user
  /db/users/{github_username}         GET    — Get user profile
  /db/users/{user_id}/points          PUT    — Update points/level
  /db/levels                          GET    — List all levels
  /db/levels/progress/{user_id}       GET    — Get user's level progress
  /db/levels/progress                 POST   — Save level completion
  /db/sessions                        POST   — Start a new session
  /db/sessions/{session_id}/end       PUT    — End a session
  /db/sessions/{session_id}/actions   POST   — Log a refactoring action
  /db/analyses                        POST   — Save a repo analysis
  /db/analyses/{repo_id}/latest       GET    — Get latest analysis for repo
  /db/cities                          POST   — Save a city (with cityData JSON)
  /db/cities/{city_id}                GET    — Load a city
  /db/repos                           POST   — Register a repository
  /db/repos/user/{user_id}            GET    — List repos for user
  /db/staged                          POST   — Stage a change
  /db/staged/session/{session_id}     GET    — Get staged changes for session
  /db/staged/{change_id}/commit       PUT    — Mark change as committed
"""

from fastapi import FastAPI, HTTPException, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import Response as FastResponse
from pydantic import BaseModel, Field
from typing import Optional, List
from datetime import datetime
import asyncpg
import subprocess
import tempfile
import os
import json

# ═══════════════════════════════════════════════════════════
#  CONFIG
# ═══════════════════════════════════════════════════════════

DB_HOST = os.getenv("DB_HOST", "localhost")
DB_PORT = int(os.getenv("DB_PORT", "5432"))
DB_NAME = os.getenv("DB_NAME", "educode_db")
DB_USER = os.getenv("DB_USER", "postgres")
DB_PASS = os.getenv("DB_PASS", "YOUR_DB_PASSWORD_HERE")  # Change this!

app = FastAPI(title="EduCode VR Database API", version="1.0.0")

# Allow Unity to call from anywhere
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)

pool: asyncpg.Pool = None


# ═══════════════════════════════════════════════════════════
#  STARTUP / SHUTDOWN
# ═══════════════════════════════════════════════════════════

@app.on_event("startup")
async def startup():
    global pool
    pool = await asyncpg.create_pool(
        host=DB_HOST, port=DB_PORT,
        database=DB_NAME, user=DB_USER, password=DB_PASS,
        min_size=2, max_size=10
    )

@app.on_event("shutdown")
async def shutdown():
    if pool:
        await pool.close()


# ═══════════════════════════════════════════════════════════
#  REQUEST / RESPONSE MODELS
# ═══════════════════════════════════════════════════════════

# --- Users ---
class RegisterUserRequest(BaseModel):
    github_username: str
    email: str
    display_name: Optional[str] = None
    avatar_url: Optional[str] = None

class UserResponse(BaseModel):
    user_id: int
    github_username: str
    email: str
    display_name: Optional[str]
    avatar_url: Optional[str]
    total_points: int
    student_level: int
    skill_rating: str
    created_at: str

class UpdatePointsRequest(BaseModel):
    points_to_add: int
    new_level: Optional[int] = None
    new_skill: Optional[str] = None

# --- Levels ---
class LevelResponse(BaseModel):
    level_id: int
    level_number: int
    title: str
    description: Optional[str]
    difficulty_level: str
    principle_focus: Optional[str]
    max_hints: int
    max_stars: int
    ai_system_prompt: Optional[str]

class LevelProgressRequest(BaseModel):
    user_id: int
    level_id: int
    stars_earned: int
    time_secs: Optional[int] = None

class LevelProgressResponse(BaseModel):
    level_id: int
    level_number: int
    title: str
    is_unlocked: bool
    best_stars: int
    attempts: int
    best_time_secs: Optional[int]

# --- Sessions ---
class StartSessionRequest(BaseModel):
    user_id: int
    level_id: Optional[int] = None
    city_id: Optional[int] = None
    mode_type: str  # "github", "open_world", "escape_room"
    repo_id: Optional[int] = None
    branch_name: Optional[str] = None
    mode_config: Optional[dict] = None

class EndSessionRequest(BaseModel):
    stars_earned: int = 0
    score_earned: int = 0
    hints_used: int = 0

class SessionActionRequest(BaseModel):
    element_id: Optional[int] = None
    action_type: str  # "RENAME_PARAMETER", "ADD_PARAMETER", etc.
    action_detail: Optional[dict] = None
    code_before: Optional[str] = None
    code_after: Optional[str] = None
    success: bool = True
    error_message: Optional[str] = None

# --- Analyses ---
class SaveAnalysisRequest(BaseModel):
    repo_id: int
    branch_name: str = "main"
    commit_hash: Optional[str] = None
    ai_model_version: Optional[str] = None
    total_classes: int = 0
    clean_count: int = 0
    smell_count: int = 0
    average_quality: Optional[float] = None
    elements: Optional[List[dict]] = None       # code elements
    relationships: Optional[List[dict]] = None  # class relationships

# --- Cities ---
class SaveCityRequest(BaseModel):
    analysis_id: Optional[int] = None
    city_name: str
    source_origin: Optional[str] = None         # "github", "ai_generated"
    city_data_json: dict                         # full cityData.json content

# --- Repos ---
class RegisterRepoRequest(BaseModel):
    owner_name: str
    repo_name: str
    repo_url: str
    default_branch: str = "main"
    is_private: bool = False
    added_by: Optional[int] = None

# --- Staged Changes ---
class StageChangeRequest(BaseModel):
    session_id: int
    file_path: str
    content: Optional[str] = None
    commit_message: Optional[str] = None
    change_type: str = "modified"  # "modified", "new", "deleted", "staged"
    is_selected: bool = True


# ═══════════════════════════════════════════════════════════
#  HEALTH CHECK
# ═══════════════════════════════════════════════════════════

@app.get("/db/health")
async def db_health():
    try:
        async with pool.acquire() as conn:
            result = await conn.fetchval("SELECT 1")
        return {"status": "healthy", "database": "connected"}
    except Exception as e:
        return {"status": "unhealthy", "error": str(e)}


# ═══════════════════════════════════════════════════════════
#  USERS
# ═══════════════════════════════════════════════════════════

@app.post("/db/users/register", response_model=UserResponse)
async def register_user(req: RegisterUserRequest):
    async with pool.acquire() as conn:
        # Check existing
        existing = await conn.fetchrow(
            "SELECT user_id FROM users WHERE github_username = $1 OR email = $2",
            req.github_username, req.email
        )
        if existing:
            # Return existing user instead of error
            row = await conn.fetchrow(
                "SELECT * FROM users WHERE user_id = $1", existing["user_id"]
            )
            return _user_from_row(row)

        row = await conn.fetchrow("""
            INSERT INTO users (github_username, email, display_name, avatar_url)
            VALUES ($1, $2, $3, $4)
            RETURNING *
        """, req.github_username, req.email, req.display_name, req.avatar_url)
        
        # Unlock level 1 for new user
        await conn.execute("""
            INSERT INTO level_progress (user_id, level_id, is_unlocked)
            SELECT $1, level_id, true FROM levels WHERE level_number = 1
            ON CONFLICT (user_id, level_id) DO NOTHING
        """, row["user_id"])
        
        return _user_from_row(row)


@app.get("/db/users/{github_username}", response_model=UserResponse)
async def get_user(github_username: str):
    async with pool.acquire() as conn:
        row = await conn.fetchrow(
            "SELECT * FROM users WHERE github_username = $1", github_username
        )
        if not row:
            raise HTTPException(404, "User not found")
        return _user_from_row(row)


@app.put("/db/users/{user_id}/points")
async def update_points(user_id: int, req: UpdatePointsRequest):
    async with pool.acquire() as conn:
        await conn.execute("""
            UPDATE users SET
                total_points = total_points + $2,
                student_level = COALESCE($3, student_level),
                skill_rating = COALESCE($4, skill_rating)::skill_tier
            WHERE user_id = $1
        """, user_id, req.points_to_add, req.new_level,
             req.new_skill)
        return {"ok": True}


def _user_from_row(row):
    return UserResponse(
        user_id=row["user_id"],
        github_username=row["github_username"],
        email=row["email"],
        display_name=row["display_name"],
        avatar_url=row["avatar_url"],
        total_points=row["total_points"],
        student_level=row["student_level"],
        skill_rating=row["skill_rating"],
        created_at=row["created_at"].isoformat()
    )


# ═══════════════════════════════════════════════════════════
#  LEVELS
# ═══════════════════════════════════════════════════════════

@app.get("/db/levels", response_model=List[LevelResponse])
async def list_levels():
    async with pool.acquire() as conn:
        rows = await conn.fetch(
            "SELECT * FROM levels ORDER BY level_number"
        )
        return [LevelResponse(
            level_id=r["level_id"],
            level_number=r["level_number"],
            title=r["title"],
            description=r["description"],
            difficulty_level=r["difficulty_level"],
            principle_focus=r["principle_focus"],
            max_hints=r["max_hints"],
            max_stars=r["max_stars"],
            ai_system_prompt=r["ai_system_prompt"],
        ) for r in rows]


@app.get("/db/levels/progress/{user_id}", response_model=List[LevelProgressResponse])
async def get_level_progress(user_id: int):
    async with pool.acquire() as conn:
        rows = await conn.fetch("""
            SELECT l.level_id, l.level_number, l.title,
                   COALESCE(lp.is_unlocked, CASE WHEN l.level_number = 1 THEN true ELSE false END) AS is_unlocked,
                   COALESCE(lp.best_stars, 0) AS best_stars,
                   COALESCE(lp.attempts, 0) AS attempts,
                   lp.best_time_secs
            FROM levels l
            LEFT JOIN level_progress lp ON lp.level_id = l.level_id AND lp.user_id = $1
            ORDER BY l.level_number
        """, user_id)
        return [LevelProgressResponse(
            level_id=r["level_id"],
            level_number=r["level_number"],
            title=r["title"],
            is_unlocked=r["is_unlocked"],
            best_stars=r["best_stars"],
            attempts=r["attempts"],
            best_time_secs=r["best_time_secs"],
        ) for r in rows]


@app.post("/db/levels/progress")
async def save_level_progress(req: LevelProgressRequest):
    async with pool.acquire() as conn:
        async with conn.transaction():
            # Upsert progress
            await conn.execute("""
                INSERT INTO level_progress (user_id, level_id, is_unlocked, best_stars, attempts, best_time_secs, first_completed_at, last_attempted_at)
                VALUES ($1, $2, true, $3, 1, $4, now(), now())
                ON CONFLICT (user_id, level_id) DO UPDATE SET
                    best_stars = GREATEST(level_progress.best_stars, $3),
                    attempts = level_progress.attempts + 1,
                    best_time_secs = CASE
                        WHEN $4 IS NOT NULL AND (level_progress.best_time_secs IS NULL OR $4 < level_progress.best_time_secs)
                        THEN $4 ELSE level_progress.best_time_secs END,
                    first_completed_at = COALESCE(level_progress.first_completed_at, now()),
                    last_attempted_at = now()
            """, req.user_id, req.level_id, req.stars_earned, req.time_secs)

            # Unlock next level if earned at least 1 star
            if req.stars_earned > 0:
                await conn.execute("""
                    INSERT INTO level_progress (user_id, level_id, is_unlocked)
                    SELECT $1, l.level_id, true
                    FROM levels l
                    WHERE l.level_number = (
                        SELECT level_number + 1 FROM levels WHERE level_id = $2
                    )
                    ON CONFLICT (user_id, level_id) DO UPDATE SET is_unlocked = true
                """, req.user_id, req.level_id)

            # Add points
            points = req.stars_earned * 100
            await conn.execute(
                "UPDATE users SET total_points = total_points + $2 WHERE user_id = $1",
                req.user_id, points
            )

        return {"ok": True, "points_awarded": points}


# ═══════════════════════════════════════════════════════════
#  SESSIONS
# ═══════════════════════════════════════════════════════════

@app.post("/db/sessions")
async def start_session(req: StartSessionRequest):
    async with pool.acquire() as conn:
        config_json = json.dumps(req.mode_config) if req.mode_config else "{}"
        row = await conn.fetchrow("""
            INSERT INTO sessions (user_id, level_id, city_id, mode_type, repo_id, branch_name, mode_config)
            VALUES ($1, $2, $3, $4::session_mode, $5, $6, $7::jsonb)
            RETURNING session_id, start_time
        """, req.user_id, req.level_id, req.city_id, req.mode_type,
             req.repo_id, req.branch_name, config_json)
        return {
            "session_id": row["session_id"],
            "start_time": row["start_time"].isoformat()
        }


@app.put("/db/sessions/{session_id}/end")
async def end_session(session_id: int, req: EndSessionRequest):
    async with pool.acquire() as conn:
        await conn.execute("""
            UPDATE sessions SET
                status = 'completed'::session_status,
                stars_earned = $2,
                score_earned = $3,
                hints_used = $4,
                end_time = now()
            WHERE session_id = $1
        """, session_id, req.stars_earned, req.score_earned, req.hints_used)
        return {"ok": True}


@app.post("/db/sessions/{session_id}/actions")
async def log_action(session_id: int, req: SessionActionRequest):
    async with pool.acquire() as conn:
        detail_json = json.dumps(req.action_detail) if req.action_detail else None
        row = await conn.fetchrow("""
            INSERT INTO session_actions
                (session_id, element_id, action_type, action_detail,
                 code_before, code_after, success, error_message)
            VALUES ($1, $2, $3::refactor_action, $4::jsonb, $5, $6, $7, $8)
            RETURNING action_id
        """, session_id, req.element_id, req.action_type, detail_json,
             req.code_before, req.code_after, req.success, req.error_message)
        return {"action_id": row["action_id"]}


# ═══════════════════════════════════════════════════════════
#  ANALYSES
# ═══════════════════════════════════════════════════════════

@app.post("/db/analyses")
async def save_analysis(req: SaveAnalysisRequest):
    async with pool.acquire() as conn:
        async with conn.transaction():
            row = await conn.fetchrow("""
                INSERT INTO repo_analyses
                    (repo_id, branch_name, commit_hash, ai_model_version,
                     total_classes, clean_count, smell_count, average_quality)
                VALUES ($1, $2, $3, $4, $5, $6, $7, $8)
                RETURNING analysis_id
            """, req.repo_id, req.branch_name, req.commit_hash,
                 req.ai_model_version, req.total_classes, req.clean_count,
                 req.smell_count, req.average_quality)

            analysis_id = row["analysis_id"]

            # Save code elements
            if req.elements:
                for elem in req.elements:
                    elem_row = await conn.fetchrow("""
                        INSERT INTO code_elements
                            (analysis_id, element_type, element_name, file_path,
                             java_code, methods, constructors, attributes,
                             metric_loc, metric_wmc, metric_cbo, metric_dit,
                             metric_rfc, metric_lcom, quality_score, primary_smell,
                             smell_confidence, color_hex, recommendations, hints)
                        VALUES ($1, $2::element_kind, $3, $4, $5,
                                $6::jsonb, $7::jsonb, $8::jsonb,
                                $9, $10, $11, $12, $13, $14, $15, $16, $17, $18,
                                $19::jsonb, $20::jsonb)
                        RETURNING element_id
                    """,
                        analysis_id,
                        elem.get("type", "class"),
                        elem.get("name", "Unknown"),
                        elem.get("filePath"),
                        elem.get("javaCode"),
                        json.dumps(elem.get("methods", [])),
                        json.dumps(elem.get("constructors", [])),
                        json.dumps(elem.get("attributes", [])),
                        elem.get("linesOfCode", 0),
                        elem.get("wmc", 0),
                        elem.get("cbo", 0),
                        elem.get("dit", 0),
                        elem.get("rfc", 0),
                        elem.get("lcom", 0.0),
                        elem.get("qualityScore"),
                        elem.get("primarySmell"),
                        elem.get("smellConfidence"),
                        elem.get("color"),
                        json.dumps(elem.get("recommendations", [])),
                        json.dumps(elem.get("hints", []))
                    )

                    # Save individual smells
                    for smell in elem.get("allSmells", []):
                        await conn.execute("""
                            INSERT INTO code_smells
                                (element_id, category, confidence, is_primary, ai_explanation)
                            VALUES ($1, $2, $3, $4, $5)
                        """,
                            elem_row["element_id"],
                            smell.get("name", "Unknown"),
                            smell.get("confidence"),
                            smell.get("is_primary", False),
                            smell.get("description")
                        )

            # Save relationships
            if req.relationships:
                for rel in req.relationships:
                    # Look up element IDs by name
                    from_id = await conn.fetchval("""
                        SELECT element_id FROM code_elements
                        WHERE analysis_id = $1 AND element_name = $2 LIMIT 1
                    """, analysis_id, rel.get("from"))
                    to_id = await conn.fetchval("""
                        SELECT element_id FROM code_elements
                        WHERE analysis_id = $1 AND element_name = $2 LIMIT 1
                    """, analysis_id, rel.get("to"))

                    if from_id and to_id:
                        await conn.execute("""
                            INSERT INTO class_relationships
                                (analysis_id, from_element_id, to_element_id, rel_type)
                            VALUES ($1, $2, $3, $4::relationship_kind)
                            ON CONFLICT DO NOTHING
                        """, analysis_id, from_id, to_id,
                             rel.get("type", "association"))

        return {"analysis_id": analysis_id}


@app.get("/db/analyses/{repo_id}/latest")
async def get_latest_analysis(repo_id: int):
    async with pool.acquire() as conn:
        analysis = await conn.fetchrow("""
            SELECT * FROM repo_analyses
            WHERE repo_id = $1 ORDER BY analyzed_at DESC LIMIT 1
        """, repo_id)

        if not analysis:
            raise HTTPException(404, "No analysis found for this repo")

        aid = analysis["analysis_id"]

        elements = await conn.fetch("""
            SELECT * FROM code_elements WHERE analysis_id = $1
        """, aid)

        rels = await conn.fetch("""
            SELECT cr.*, ce1.element_name AS from_name, ce2.element_name AS to_name
            FROM class_relationships cr
            JOIN code_elements ce1 ON ce1.element_id = cr.from_element_id
            JOIN code_elements ce2 ON ce2.element_id = cr.to_element_id
            WHERE cr.analysis_id = $1
        """, aid)

        return {
            "analysis_id": aid,
            "repo_id": analysis["repo_id"],
            "branch_name": analysis["branch_name"],
            "commit_hash": analysis["commit_hash"],
            "total_classes": analysis["total_classes"],
            "clean_count": analysis["clean_count"],
            "smell_count": analysis["smell_count"],
            "average_quality": float(analysis["average_quality"]) if analysis["average_quality"] else None,
            "analyzed_at": analysis["analyzed_at"].isoformat(),
            "elements": [_element_dict(e) for e in elements],
            "relationships": [{
                "from": r["from_name"],
                "to": r["to_name"],
                "type": r["rel_type"]
            } for r in rels]
        }


def _element_dict(e):
    return {
        "element_id": e["element_id"],
        "name": e["element_name"],
        "type": e["element_type"],
        "filePath": e["file_path"],
        "javaCode": e["java_code"],
        "methods": json.loads(e["methods"]) if e["methods"] else [],
        "constructors": json.loads(e["constructors"]) if e["constructors"] else [],
        "attributes": json.loads(e["attributes"]) if e["attributes"] else [],
        "linesOfCode": e["metric_loc"],
        "wmc": e["metric_wmc"],
        "cbo": e["metric_cbo"],
        "dit": e["metric_dit"],
        "rfc": e["metric_rfc"],
        "lcom": float(e["metric_lcom"]) if e["metric_lcom"] else 0,
        "qualityScore": float(e["quality_score"]) if e["quality_score"] else 0,
        "primarySmell": e["primary_smell"],
        "smellConfidence": float(e["smell_confidence"]) if e["smell_confidence"] else 0,
        "color": e["color_hex"],
        "recommendations": json.loads(e["recommendations"]) if e["recommendations"] else [],
        "hints": json.loads(e["hints"]) if e["hints"] else [],
    }


# ═══════════════════════════════════════════════════════════
#  CITIES
# ═══════════════════════════════════════════════════════════

@app.post("/db/cities")
async def save_city(req: SaveCityRequest):
    async with pool.acquire() as conn:
        row = await conn.fetchrow("""
            INSERT INTO cities (analysis_id, city_name, source_origin, city_data_json)
            VALUES ($1, $2, $3, $4::jsonb)
            RETURNING city_id
        """, req.analysis_id, req.city_name, req.source_origin,
             json.dumps(req.city_data_json))
        return {"city_id": row["city_id"]}


@app.get("/db/cities/{city_id}")
async def get_city(city_id: int):
    async with pool.acquire() as conn:
        row = await conn.fetchrow(
            "SELECT * FROM cities WHERE city_id = $1", city_id
        )
        if not row:
            raise HTTPException(404, "City not found")
        return {
            "city_id": row["city_id"],
            "city_name": row["city_name"],
            "source_origin": row["source_origin"],
            "city_data_json": json.loads(row["city_data_json"]) if row["city_data_json"] else None,
            "created_at": row["created_at"].isoformat()
        }


# ═══════════════════════════════════════════════════════════
#  REPOSITORIES
# ═══════════════════════════════════════════════════════════

@app.post("/db/repos")
async def register_repo(req: RegisterRepoRequest):
    async with pool.acquire() as conn:
        row = await conn.fetchrow("""
            INSERT INTO repositories (owner_name, repo_name, repo_url, default_branch, is_private, added_by)
            VALUES ($1, $2, $3, $4, $5, $6)
            ON CONFLICT (owner_name, repo_name) DO UPDATE SET
                repo_url = $3, default_branch = $4, is_private = $5
            RETURNING repo_id
        """, req.owner_name, req.repo_name, req.repo_url,
             req.default_branch, req.is_private, req.added_by)
        return {"repo_id": row["repo_id"]}


@app.get("/db/repos/user/{user_id}")
async def list_user_repos(user_id: int):
    async with pool.acquire() as conn:
        rows = await conn.fetch("""
            SELECT * FROM repositories WHERE added_by = $1 ORDER BY created_at DESC
        """, user_id)
        return [{
            "repo_id": r["repo_id"],
            "owner_name": r["owner_name"],
            "repo_name": r["repo_name"],
            "full_name": r["full_name"],
            "repo_url": r["repo_url"],
            "default_branch": r["default_branch"],
            "is_private": r["is_private"]
        } for r in rows]


# ═══════════════════════════════════════════════════════════
#  STAGED CHANGES
# ═══════════════════════════════════════════════════════════

@app.post("/db/staged")
async def stage_change(req: StageChangeRequest):
    async with pool.acquire() as conn:
        row = await conn.fetchrow("""
            INSERT INTO staged_changes
                (session_id, file_path, content, commit_message, change_type, is_selected)
            VALUES ($1, $2, $3, $4, $5::change_type, $6)
            RETURNING change_id
        """, req.session_id, req.file_path, req.content,
             req.commit_message, req.change_type, req.is_selected)
        return {"change_id": row["change_id"]}


@app.get("/db/staged/session/{session_id}")
async def get_staged_changes(session_id: int):
    async with pool.acquire() as conn:
        rows = await conn.fetch("""
            SELECT * FROM staged_changes
            WHERE session_id = $1 AND is_committed = false
            ORDER BY staged_at DESC
        """, session_id)
        return [{
            "change_id": r["change_id"],
            "file_path": r["file_path"],
            "content": r["content"],
            "commit_message": r["commit_message"],
            "change_type": r["change_type"],
            "is_selected": r["is_selected"],
            "staged_at": r["staged_at"].isoformat()
        } for r in rows]


@app.put("/db/staged/{change_id}/commit")
async def mark_committed(change_id: int, commit_hash: Optional[str] = None):
    async with pool.acquire() as conn:
        await conn.execute("""
            UPDATE staged_changes SET
                is_committed = true,
                committed_hash = $2,
                committed_at = now()
            WHERE change_id = $1
        """, change_id, commit_hash)
        return {"ok": True}


# ═══════════════════════════════════════════════════════════
#  UML DIAGRAM GENERATOR
# ═══════════════════════════════════════════════════════════

@app.post("/db/uml")
async def generate_uml(request: Request):
    """Generate a UML class diagram PNG from cityData JSON."""
    body = await request.json()
    classes = body.get("classes", [])
    relationships = body.get("relationships", [])

    lines = [
        "@startuml",
        "skinparam classAttributeIconSize 0",
        "skinparam classFontSize 14",
        "skinparam classHeaderBackgroundColor #2C3E50",
        "skinparam classFontColor white",
        "skinparam classBackgroundColor #34495E",
        "skinparam classBorderColor #1ABC9C",
        "skinparam ArrowColor #1ABC9C",
        "skinparam backgroundColor #1A1A2E",
        "skinparam defaultFontColor white",
        "skinparam shadowing false",
        "left to right direction",
        "",
    ]

    for cls in classes:
        name = cls.get("name", "Unknown")
        cls_type = cls.get("type", "class").lower()
        safe_name = name.replace(" ", "_").replace("-", "_").replace(".", "_")

        if cls_type == "interface":
            keyword = "interface"
        elif cls_type == "abstract":
            keyword = "abstract class"
        elif cls_type == "enum":
            keyword = "enum"
        else:
            keyword = "class"

        lines.append(f'{keyword} "{name}" as {safe_name} {{')

        for attr in cls.get("attributes", []):
            lines.append(f"  - {attr}")

        if cls.get("attributes") and (cls.get("constructors") or cls.get("methods")):
            lines.append("  ..")

        for con in cls.get("constructors", []):
            lines.append(f"  + <<create>> {con}")

        for method in cls.get("methods", []):
            lines.append(f"  + {method}()")

        lines.append("}")
        lines.append("")

    for rel in relationships:
        from_cls = rel.get("from", "")
        to_cls = rel.get("to", "")
        rel_type = rel.get("type", "dependency").lower()

        if not from_cls or not to_cls:
            continue

        from_id = from_cls.replace(" ", "_").replace("-", "_").replace(".", "_")
        to_id = to_cls.replace(" ", "_").replace("-", "_").replace(".", "_")

        if rel_type in ("inheritance", "extends", "implements"):
            lines.append(f"{to_id} <|-- {from_id}")
        elif rel_type in ("composition", "composes"):
            lines.append(f"{to_id} *-- {from_id}")
        elif rel_type in ("aggregation", "aggregates"):
            lines.append(f"{to_id} o-- {from_id}")
        else:
            lines.append(f"{from_id} ..> {to_id}")

    lines.append("")
    lines.append("@enduml")
    puml_text = "\n".join(lines)

    with tempfile.TemporaryDirectory() as tmpdir:
        puml_path = os.path.join(tmpdir, "diagram.puml")
        png_path = os.path.join(tmpdir, "diagram.png")

        with open(puml_path, "w", encoding="utf-8") as f:
            f.write(puml_text)

        result = subprocess.run(
            ["plantuml", "-tpng", "-o", tmpdir, puml_path],
            capture_output=True, text=True, timeout=30
        )

        if result.returncode != 0:
            raise HTTPException(500, f"PlantUML render failed: {result.stderr}")

        if not os.path.exists(png_path):
            raise HTTPException(500, "PlantUML did not produce output")

        with open(png_path, "rb") as f:
            png_bytes = f.read()

    return FastResponse(content=png_bytes, media_type="image/png")


# ═══════════════════════════════════════════════════════════
#  LEADERBOARD
# ═══════════════════════════════════════════════════════════

@app.get("/db/leaderboard")
async def leaderboard(limit: int = 20):
    async with pool.acquire() as conn:
        rows = await conn.fetch("""
            SELECT user_id, github_username, display_name,
                   total_points, student_level, skill_rating
            FROM users
            ORDER BY total_points DESC
            LIMIT $1
        """, limit)
        return [{
            "rank": i + 1,
            "user_id": r["user_id"],
            "github_username": r["github_username"],
            "display_name": r["display_name"],
            "total_points": r["total_points"],
            "student_level": r["student_level"],
            "skill_rating": r["skill_rating"]
        } for i, r in enumerate(rows)]


# ═══════════════════════════════════════════════════════════
#  RUN
# ═══════════════════════════════════════════════════════════

if __name__ == "__main__":
    import uvicorn
    uvicorn.run(app, host="0.0.0.0", port=8001)
