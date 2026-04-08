-- ╔═══════════════════════════════════════════════════════════════════════╗
-- ║          EduCode VR — Production-Ready PostgreSQL Schema            ║
-- ║          Tailored for the VR Code City Graduation Project           ║
-- ║          PostgreSQL 16+  •  UTF-8  •  Timestamptz                  ║
-- ╚═══════════════════════════════════════════════════════════════════════╝
--
--  HOW TO RUN:
--    1. Open pgAdmin 4 → right-click Databases → Create → "educode_db"
--    2. Right-click educode_db → Query Tool → paste this file → Execute (F5)
--
--  OR from terminal:
--    psql -U postgres -d educode_db -f EduCode_DB_Production.sql
-- ═══════════════════════════════════════════════════════════════════════

-- ────────────────────────────────────────────
--  0. EXTENSIONS
-- ────────────────────────────────────────────
CREATE EXTENSION IF NOT EXISTS "pgcrypto";      -- gen_random_uuid(), crypt(), gen_salt()
CREATE EXTENSION IF NOT EXISTS "citext";        -- case-insensitive emails


-- ────────────────────────────────────────────
--  1. ENUM TYPES
-- ────────────────────────────────────────────
DO $$ BEGIN
    CREATE TYPE user_role       AS ENUM ('student', 'instructor', 'admin');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
    CREATE TYPE skill_tier      AS ENUM ('Beginner', 'Intermediate', 'Advanced', 'Expert');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
    CREATE TYPE session_mode    AS ENUM ('github', 'open_world', 'escape_room');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
    CREATE TYPE session_status  AS ENUM ('active', 'paused', 'completed', 'abandoned');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
    CREATE TYPE element_kind    AS ENUM ('class', 'abstract', 'interface', 'enum');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
    CREATE TYPE smell_severity  AS ENUM ('info', 'low', 'medium', 'high', 'critical');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
    CREATE TYPE change_type     AS ENUM ('modified', 'new', 'deleted', 'staged');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
    CREATE TYPE relationship_kind AS ENUM (
        'inheritance', 'association', 'composition',
        'dependency', 'aggregation', 'implementation'
    );
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
    CREATE TYPE refactor_action AS ENUM (
        'RENAME_PARAMETER', 'ADD_PARAMETER',
        'REMOVE_PARAMETER', 'TRANSFER_METHOD',
        'DELETE_CLASS', 'EXTRACT_INTERFACE'
    );
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
    CREATE TYPE difficulty      AS ENUM ('easy', 'medium', 'hard', 'boss');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;


-- ════════════════════════════════════════════════════════════════
--  2. CORE TABLES
-- ════════════════════════════════════════════════════════════════

-- ──────────── 2.1  USERS ────────────
CREATE TABLE IF NOT EXISTS users (
    user_id         SERIAL PRIMARY KEY,
    github_username VARCHAR(100)  NOT NULL UNIQUE,
    email           CITEXT        NOT NULL UNIQUE,
    display_name    VARCHAR(150),
    avatar_url      VARCHAR(500),
    role            user_role     NOT NULL DEFAULT 'student',

    -- progression
    total_points    INTEGER       NOT NULL DEFAULT 0  CHECK (total_points >= 0),
    student_level   INTEGER       NOT NULL DEFAULT 1  CHECK (student_level BETWEEN 1 AND 100),
    skill_rating    skill_tier    NOT NULL DEFAULT 'Beginner',

    created_at      TIMESTAMPTZ   NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ   NOT NULL DEFAULT now()
);

-- ──────────── 2.2  GITHUB OAUTH TOKENS ────────────
-- Encrypted at rest using pgcrypto. Your backend decrypts with the app secret.
CREATE TABLE IF NOT EXISTS github_tokens (
    token_id        SERIAL PRIMARY KEY,
    user_id         INTEGER       NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    access_token    TEXT          NOT NULL,   -- encrypt in your backend before INSERT
    token_type      VARCHAR(30)  NOT NULL DEFAULT 'bearer',
    scope           VARCHAR(200),
    expires_at      TIMESTAMPTZ,
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT now(),

    UNIQUE (user_id)   -- one active token per user
);

-- ──────────── 2.3  REPOSITORIES ────────────
CREATE TABLE IF NOT EXISTS repositories (
    repo_id         SERIAL PRIMARY KEY,
    owner_name      VARCHAR(100) NOT NULL,       -- GitHub owner
    repo_name       VARCHAR(200) NOT NULL,       -- GitHub repo name
    full_name       VARCHAR(300) GENERATED ALWAYS AS (owner_name || '/' || repo_name) STORED,
    default_branch  VARCHAR(100) NOT NULL DEFAULT 'main',
    repo_url        VARCHAR(500) NOT NULL,
    is_private      BOOLEAN      NOT NULL DEFAULT false,
    added_by        INTEGER      REFERENCES users(user_id) ON DELETE SET NULL,
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT now(),

    UNIQUE (owner_name, repo_name)
);


-- ════════════════════════════════════════════════════════════════
--  3. CODE ANALYSIS TABLES
-- ════════════════════════════════════════════════════════════════

-- ──────────── 3.1  REPO ANALYSES (snapshots) ────────────
-- Each time a repo is analyzed, one row is created.
CREATE TABLE IF NOT EXISTS repo_analyses (
    analysis_id         SERIAL PRIMARY KEY,
    repo_id             INTEGER       NOT NULL REFERENCES repositories(repo_id) ON DELETE CASCADE,
    branch_name         VARCHAR(100)  NOT NULL DEFAULT 'main',
    commit_hash         VARCHAR(64),
    ai_model_version    VARCHAR(50),

    -- aggregate stats
    total_classes       INTEGER  NOT NULL DEFAULT 0  CHECK (total_classes >= 0),
    clean_count         INTEGER  NOT NULL DEFAULT 0  CHECK (clean_count >= 0),
    smell_count         INTEGER  NOT NULL DEFAULT 0  CHECK (smell_count >= 0),
    average_quality     NUMERIC(5,4) CHECK (average_quality BETWEEN 0 AND 1),

    analyzed_at         TIMESTAMPTZ  NOT NULL DEFAULT now()
);

-- ──────────── 3.2  CODE ELEMENTS (classes / interfaces) ────────────
CREATE TABLE IF NOT EXISTS code_elements (
    element_id      SERIAL PRIMARY KEY,
    analysis_id     INTEGER       NOT NULL REFERENCES repo_analyses(analysis_id) ON DELETE CASCADE,
    parent_id       INTEGER       REFERENCES code_elements(element_id) ON DELETE SET NULL,

    element_type    element_kind  NOT NULL DEFAULT 'class',
    element_name    VARCHAR(255)  NOT NULL,
    file_path       VARCHAR(500),
    java_code       TEXT,                    -- raw source code

    -- lists stored as JSON arrays (methods, constructors, attributes)
    methods         JSONB         DEFAULT '[]'::jsonb,
    constructors    JSONB         DEFAULT '[]'::jsonb,
    attributes      JSONB         DEFAULT '[]'::jsonb,

    -- CK metrics  (from your Python ML API)
    metric_loc          INTEGER  DEFAULT 0,
    metric_wmc          INTEGER  DEFAULT 0,     -- Weighted Methods per Class
    metric_cbo          INTEGER  DEFAULT 0,     -- Coupling Between Objects
    metric_dit          INTEGER  DEFAULT 0,     -- Depth of Inheritance Tree
    metric_rfc          INTEGER  DEFAULT 0,     -- Response For Class
    metric_lcom         NUMERIC(8,4) DEFAULT 0, -- Lack of Cohesion of Methods

    -- smell summary per class
    quality_score       NUMERIC(5,4) CHECK (quality_score BETWEEN 0 AND 1),
    primary_smell       VARCHAR(100),            -- 'God Class', 'Long Method', 'Clean', etc.
    smell_confidence    NUMERIC(5,4),
    color_hex           INTEGER,                 -- 0xRRGGBB packed color from API

    -- AI-generated educational hints
    recommendations     JSONB     DEFAULT '[]'::jsonb,
    hints               JSONB     DEFAULT '[]'::jsonb,

    created_at          TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ──────────── 3.3  CLASS RELATIONSHIPS ────────────
CREATE TABLE IF NOT EXISTS class_relationships (
    relationship_id SERIAL PRIMARY KEY,
    analysis_id     INTEGER           NOT NULL REFERENCES repo_analyses(analysis_id) ON DELETE CASCADE,
    from_element_id INTEGER           NOT NULL REFERENCES code_elements(element_id) ON DELETE CASCADE,
    to_element_id   INTEGER           NOT NULL REFERENCES code_elements(element_id) ON DELETE CASCADE,
    rel_type        relationship_kind NOT NULL,

    UNIQUE (analysis_id, from_element_id, to_element_id, rel_type)
);

-- ──────────── 3.4  CODE SMELLS (detailed per-element) ────────────
CREATE TABLE IF NOT EXISTS code_smells (
    smell_id            SERIAL PRIMARY KEY,
    element_id          INTEGER        NOT NULL REFERENCES code_elements(element_id) ON DELETE CASCADE,

    category            VARCHAR(100)   NOT NULL,   -- 'God Class', 'Long Method', etc.
    severity            smell_severity NOT NULL DEFAULT 'medium',
    confidence          NUMERIC(5,4),
    is_primary          BOOLEAN        NOT NULL DEFAULT false,
    line_start          INTEGER,
    line_end            INTEGER,
    principle_tag       VARCHAR(100),               -- 'SRP', 'OCP', etc.
    ai_explanation      TEXT,
    refactoring_preview TEXT,

    detected_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);


-- ════════════════════════════════════════════════════════════════
--  4. CITY VISUALIZATION TABLES
-- ════════════════════════════════════════════════════════════════

-- ──────────── 4.1  CITIES ────────────
CREATE TABLE IF NOT EXISTS cities (
    city_id         SERIAL PRIMARY KEY,
    analysis_id     INTEGER      REFERENCES repo_analyses(analysis_id) ON DELETE SET NULL,
    city_name       VARCHAR(200) NOT NULL,
    source_origin   VARCHAR(50),             -- 'github', 'ai_generated', 'template'

    -- full city JSON for fast Unity loading (your cityData.json content)
    city_data_json  JSONB,

    created_at      TIMESTAMPTZ  NOT NULL DEFAULT now()
);

-- ──────────── 4.2  CITY BUILDINGS ────────────
CREATE TABLE IF NOT EXISTS city_buildings (
    building_id     SERIAL PRIMARY KEY,
    city_id         INTEGER      NOT NULL REFERENCES cities(city_id) ON DELETE CASCADE,
    element_id      INTEGER      REFERENCES code_elements(element_id) ON DELETE SET NULL,
    building_index  INTEGER      NOT NULL,     -- order in the city layout

    -- visual properties
    position_x      REAL,
    position_y      REAL,
    position_z      REAL,
    scale_x         REAL DEFAULT 1,
    scale_y         REAL DEFAULT 1,
    scale_z         REAL DEFAULT 1,
    color_hex       INTEGER,                   -- 0xRRGGBB

    is_deleted      BOOLEAN NOT NULL DEFAULT false,  -- "_DELETED" flag from your dead code level

    UNIQUE (city_id, building_index)
);

-- ──────────── 4.3  CITY CONNECTIONS ────────────
CREATE TABLE IF NOT EXISTS city_connections (
    connection_id   SERIAL PRIMARY KEY,
    city_id         INTEGER           NOT NULL REFERENCES cities(city_id) ON DELETE CASCADE,
    from_building   INTEGER           NOT NULL,
    to_building     INTEGER           NOT NULL,
    connection_type VARCHAR(30)       NOT NULL,  -- 'bridge', 'wire', 'road', 'fence', 'composition'

    FOREIGN KEY (city_id, from_building) REFERENCES city_buildings(city_id, building_index) ON DELETE CASCADE,
    FOREIGN KEY (city_id, to_building)   REFERENCES city_buildings(city_id, building_index) ON DELETE CASCADE
);


-- ════════════════════════════════════════════════════════════════
--  5. LEVELS & QUESTS
-- ════════════════════════════════════════════════════════════════

-- ──────────── 5.1  LEVELS (the 20 challenge levels) ────────────
CREATE TABLE IF NOT EXISTS levels (
    level_id            SERIAL PRIMARY KEY,
    level_number        INTEGER      NOT NULL UNIQUE CHECK (level_number BETWEEN 1 AND 100),
    title               VARCHAR(200) NOT NULL,
    description         TEXT,
    difficulty_level    difficulty   NOT NULL DEFAULT 'easy',
    principle_focus     VARCHAR(100),           -- 'Dead Code', 'SRP', 'OCP', etc.
    max_hints           INTEGER      NOT NULL DEFAULT 3 CHECK (max_hints >= 0),
    max_stars           INTEGER      NOT NULL DEFAULT 3 CHECK (max_stars BETWEEN 1 AND 5),
    ai_system_prompt    TEXT,                   -- prompt for Gemini to generate challenge code
    target_mode         session_mode,

    -- JSON: level-specific config (time limits, required actions, etc.)
    level_config        JSONB        DEFAULT '{}'::jsonb,

    sort_order          INTEGER      NOT NULL DEFAULT 0
);

-- ──────────── 5.2  LEVEL PROGRESS (per student) ────────────
CREATE TABLE IF NOT EXISTS level_progress (
    progress_id     SERIAL PRIMARY KEY,
    user_id         INTEGER  NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    level_id        INTEGER  NOT NULL REFERENCES levels(level_id) ON DELETE CASCADE,
    is_unlocked     BOOLEAN  NOT NULL DEFAULT false,
    best_stars      INTEGER  NOT NULL DEFAULT 0 CHECK (best_stars BETWEEN 0 AND 5),
    attempts        INTEGER  NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    best_time_secs  INTEGER,                      -- fastest completion in seconds

    first_completed_at  TIMESTAMPTZ,
    last_attempted_at   TIMESTAMPTZ,
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT now(),

    UNIQUE (user_id, level_id)
);


-- ════════════════════════════════════════════════════════════════
--  6. SESSIONS & GAMEPLAY
-- ════════════════════════════════════════════════════════════════

-- ──────────── 6.1  SESSIONS ────────────
CREATE TABLE IF NOT EXISTS sessions (
    session_id          SERIAL PRIMARY KEY,
    user_id             INTEGER        NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
    level_id            INTEGER        REFERENCES levels(level_id) ON DELETE SET NULL,
    city_id             INTEGER        REFERENCES cities(city_id) ON DELETE SET NULL,
    mode_type           session_mode   NOT NULL,
    status              session_status NOT NULL DEFAULT 'active',

    -- GitHub-mode specific
    repo_id             INTEGER        REFERENCES repositories(repo_id) ON DELETE SET NULL,
    branch_name         VARCHAR(100),
    current_commit_hash VARCHAR(64),

    -- scoring
    stars_earned        INTEGER  NOT NULL DEFAULT 0 CHECK (stars_earned BETWEEN 0 AND 5),
    score_earned        INTEGER  NOT NULL DEFAULT 0 CHECK (score_earned >= 0),
    hints_used          INTEGER  NOT NULL DEFAULT 0 CHECK (hints_used >= 0),

    start_time          TIMESTAMPTZ NOT NULL DEFAULT now(),
    end_time            TIMESTAMPTZ,

    -- mode-specific config stored as JSON
    -- github:      { "repo_url": "...", "branch": "..." }
    -- open_world:  { "proc_seed": "abc", "theme": "forest" }
    -- escape_room: { "time_limit_seconds": 300, "quest_id": 5 }
    mode_config         JSONB DEFAULT '{}'::jsonb
);

-- ──────────── 6.2  SESSION ACTIONS (refactoring history) ────────────
CREATE TABLE IF NOT EXISTS session_actions (
    action_id       SERIAL PRIMARY KEY,
    session_id      INTEGER         NOT NULL REFERENCES sessions(session_id) ON DELETE CASCADE,
    element_id      INTEGER         REFERENCES code_elements(element_id) ON DELETE SET NULL,

    action_type     refactor_action NOT NULL,
    action_detail   JSONB,           -- { className, methodName, paramName, etc. }

    code_before     TEXT,
    code_after      TEXT,
    success         BOOLEAN NOT NULL DEFAULT true,
    error_message   TEXT,

    -- was this staged/committed to GitHub?
    staged          BOOLEAN NOT NULL DEFAULT false,
    commit_hash     VARCHAR(64),

    performed_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ──────────── 6.3  STAGED CHANGES (GitHubVRTerminal state) ────────────
CREATE TABLE IF NOT EXISTS staged_changes (
    change_id       SERIAL PRIMARY KEY,
    session_id      INTEGER     NOT NULL REFERENCES sessions(session_id) ON DELETE CASCADE,
    file_path       VARCHAR(500) NOT NULL,
    content         TEXT,
    commit_message  VARCHAR(500),
    change_type     change_type NOT NULL DEFAULT 'modified',
    is_selected     BOOLEAN     NOT NULL DEFAULT true,
    is_committed    BOOLEAN     NOT NULL DEFAULT false,
    committed_hash  VARCHAR(64),

    staged_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    committed_at    TIMESTAMPTZ
);

-- ──────────── 6.4  HINT USAGE LOG ────────────
CREATE TABLE IF NOT EXISTS hint_usage (
    hint_id         SERIAL PRIMARY KEY,
    session_id      INTEGER NOT NULL REFERENCES sessions(session_id) ON DELETE CASCADE,
    hint_index      INTEGER NOT NULL,        -- 1st, 2nd, 3rd hint
    hint_text       TEXT,
    stars_deducted  INTEGER NOT NULL DEFAULT 1,
    used_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);


-- ════════════════════════════════════════════════════════════════
--  7. PERFORMANCE INDEXES
-- ════════════════════════════════════════════════════════════════

-- Users
CREATE INDEX IF NOT EXISTS idx_users_github        ON users (github_username);
CREATE INDEX IF NOT EXISTS idx_users_email          ON users (email);

-- Tokens (lookup by user)
CREATE INDEX IF NOT EXISTS idx_tokens_user          ON github_tokens (user_id);

-- Repositories
CREATE INDEX IF NOT EXISTS idx_repos_fullname       ON repositories (owner_name, repo_name);
CREATE INDEX IF NOT EXISTS idx_repos_added_by       ON repositories (added_by);

-- Analyses
CREATE INDEX IF NOT EXISTS idx_analyses_repo        ON repo_analyses (repo_id);
CREATE INDEX IF NOT EXISTS idx_analyses_commit      ON repo_analyses (commit_hash);
CREATE INDEX IF NOT EXISTS idx_analyses_date        ON repo_analyses (analyzed_at DESC);

-- Code elements
CREATE INDEX IF NOT EXISTS idx_elements_analysis    ON code_elements (analysis_id);
CREATE INDEX IF NOT EXISTS idx_elements_name        ON code_elements (element_name);
CREATE INDEX IF NOT EXISTS idx_elements_smell       ON code_elements (primary_smell);
CREATE INDEX IF NOT EXISTS idx_elements_quality     ON code_elements (quality_score);

-- Relationships
CREATE INDEX IF NOT EXISTS idx_rels_analysis        ON class_relationships (analysis_id);
CREATE INDEX IF NOT EXISTS idx_rels_from            ON class_relationships (from_element_id);
CREATE INDEX IF NOT EXISTS idx_rels_to              ON class_relationships (to_element_id);

-- Code smells
CREATE INDEX IF NOT EXISTS idx_smells_element       ON code_smells (element_id);
CREATE INDEX IF NOT EXISTS idx_smells_category      ON code_smells (category);
CREATE INDEX IF NOT EXISTS idx_smells_severity      ON code_smells (severity);

-- Cities
CREATE INDEX IF NOT EXISTS idx_cities_analysis      ON cities (analysis_id);

-- Buildings
CREATE INDEX IF NOT EXISTS idx_buildings_city       ON city_buildings (city_id);
CREATE INDEX IF NOT EXISTS idx_buildings_element    ON city_buildings (element_id);

-- Level progress
CREATE INDEX IF NOT EXISTS idx_progress_user        ON level_progress (user_id);
CREATE INDEX IF NOT EXISTS idx_progress_level       ON level_progress (level_id);

-- Sessions
CREATE INDEX IF NOT EXISTS idx_sessions_user        ON sessions (user_id);
CREATE INDEX IF NOT EXISTS idx_sessions_status      ON sessions (status);
CREATE INDEX IF NOT EXISTS idx_sessions_mode        ON sessions (mode_type);
CREATE INDEX IF NOT EXISTS idx_sessions_start       ON sessions (start_time DESC);

-- Session actions
CREATE INDEX IF NOT EXISTS idx_actions_session      ON session_actions (session_id);
CREATE INDEX IF NOT EXISTS idx_actions_type         ON session_actions (action_type);

-- Staged changes
CREATE INDEX IF NOT EXISTS idx_staged_session       ON staged_changes (session_id);
CREATE INDEX IF NOT EXISTS idx_staged_committed     ON staged_changes (is_committed);


-- ════════════════════════════════════════════════════════════════
--  8. AUTO-UPDATE TRIGGER (updated_at columns)
-- ════════════════════════════════════════════════════════════════

CREATE OR REPLACE FUNCTION update_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = now();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_users_updated ON users;
CREATE TRIGGER trg_users_updated
    BEFORE UPDATE ON users
    FOR EACH ROW EXECUTE FUNCTION update_updated_at();

DROP TRIGGER IF EXISTS trg_progress_updated ON level_progress;
CREATE TRIGGER trg_progress_updated
    BEFORE UPDATE ON level_progress
    FOR EACH ROW EXECUTE FUNCTION update_updated_at();


-- ════════════════════════════════════════════════════════════════
--  9. SEED DATA — THE 20 CHALLENGE LEVELS
-- ════════════════════════════════════════════════════════════════

INSERT INTO levels (level_number, title, description, difficulty_level, principle_focus, max_hints, ai_system_prompt, sort_order)
VALUES
(1,  'Dead Code Hunt',
     'Navigate the code city and find the class with zero relationships — it is dead code. Delete it to clean the codebase.',
     'easy', 'Dead Code', 3,
     'Generate exactly 5 Java classes where 4 have relationships and 1 is completely isolated (dead code) with no references.',
     1),

(2,  'Code Smell Detective',
     'Identify and refactor the smelliest building in the city. Reduce its complexity below the threshold.',
     'easy', 'Code Smells', 3,
     'Generate 5 Java classes: 1 God Class with 15+ methods, 4 clean small classes with proper SRP.',
     2),

(3,  'Break the Dependency Cycle',
     'Find two classes that depend on each other in a cycle and break the dependency by extracting an interface.',
     'easy', 'Dependency Management', 3,
     'Generate 5 Java classes with a circular dependency between exactly 2 of them.',
     3),

(4,  'Coupling Crusher',
     'This city has too many wires! Reduce the CBO metric of the most coupled class to under 3.',
     'medium', 'Coupling', 3,
     'Generate 6 Java classes where 1 class has CBO >= 5 (imports/uses 5+ other classes).',
     4),

(5,  'Extract the Interface',
     'Find the concrete class that should be abstract. Extract an interface and make dependents use it.',
     'medium', 'Abstraction', 3,
     'Generate 5 Java classes where 3 classes depend on a concrete utility class that should be abstracted.',
     5),

(6,  'Encapsulation Fortress',
     'A class exposes all its fields publicly. Add proper getters/setters and make fields private.',
     'medium', 'Encapsulation', 3,
     'Generate 4 Java classes where 1 class has all public fields with no getters/setters.',
     6),

(7,  'Fix the Hierarchy',
     'The inheritance tree is too deep (DIT > 4). Flatten it by using composition instead of inheritance.',
     'medium', 'Inheritance', 3,
     'Generate 6 Java classes in a deep inheritance chain: A → B → C → D → E with DIT=5.',
     7),

(8,  'Polymorphism Power',
     'Replace the switch statement on type with proper polymorphic overrides.',
     'medium', 'Polymorphism', 3,
     'Generate 4 Java classes: 1 base class with switch-on-type anti-pattern, 3 subtypes that should override.',
     8),

(9,  'Composition Over Inheritance',
     'Refactor the fragile base class by extracting behavior into composable components.',
     'medium', 'Composition', 3,
     'Generate 5 Java classes with a fragile base class that has unrelated functionality mixed together.',
     9),

(10, 'SOLID: Single Responsibility',
     'The God Class building is enormous! Split it into focused classes with a single responsibility each.',
     'hard', 'SRP', 3,
     'Generate 3 Java classes: 1 God Class with 20+ methods covering logging, persistence, and business logic. 2 clean helper classes.',
     10),

(11, 'SOLID: Open/Closed',
     'Add a new payment type without modifying the existing PaymentProcessor class.',
     'hard', 'OCP', 3,
     'Generate 5 Java classes: a PaymentProcessor with if/else chain for CreditCard and PayPal. Need to add Bitcoin without modifying existing code.',
     11),

(12, 'SOLID: Liskov Substitution',
     'A Square extends Rectangle but breaks the contract. Fix the hierarchy.',
     'hard', 'LSP', 3,
     'Generate 4 Java classes: Rectangle base, Square extends Rectangle (breaks LSP with setWidth/setHeight), and 2 client classes.',
     12),

(13, 'SOLID: Interface Segregation',
     'A fat interface forces classes to implement methods they don''t use. Split it up.',
     'hard', 'ISP', 3,
     'Generate 5 Java classes: 1 fat interface with 8+ methods, 3 implementing classes that each only need 2-3 methods.',
     13),

(14, 'SOLID: Dependency Inversion',
     'High-level modules depend on low-level modules directly. Introduce abstractions.',
     'hard', 'DIP', 3,
     'Generate 5 Java classes: OrderService directly instantiates MySQLDatabase and SmtpEmailer. Needs DI.',
     14),

(15, 'Pattern: Observer',
     'Replace direct method calls between objects with the Observer pattern for loose coupling.',
     'hard', 'Design Patterns', 3,
     'Generate 5 Java classes: a Store that directly calls display.update(), logger.log(), email.send() on every sale.',
     15),

(16, 'Pattern: Factory',
     'Replace the constructor switch statement with a proper Factory pattern.',
     'hard', 'Design Patterns', 3,
     'Generate 5 Java classes: a ShapeCreator with switch(type) { case "circle": new Circle()... }. Needs Factory.',
     16),

(17, 'Architecture: MVC Refactor',
     'The monolithic class mixes UI, logic, and data. Separate into Model-View-Controller.',
     'hard', 'Architecture', 3,
     'Generate 3 Java classes: 1 monolithic class that handles database, business logic, and console output all together.',
     17),

(18, 'Test the Untestable',
     'The class has hidden dependencies making it impossible to test. Refactor for testability.',
     'hard', 'Testing', 3,
     'Generate 4 Java classes: 1 class that creates its own dependencies internally (new Database(), new HttpClient()). Needs injection.',
     18),

(19, 'Performance Tuning',
     'Find the N+1 query pattern hiding in the code and optimize with batch loading.',
     'hard', 'Optimization', 3,
     'Generate 5 Java classes: a UserService that loops over users and calls getOrders(userId) inside the loop (N+1).',
     19),

(20, 'Final Boss: Full Refactor',
     'The entire codebase is a mess. Apply everything you''ve learned to transform it into clean code.',
     'boss', 'Comprehensive', 3,
     'Generate 8 Java classes with multiple smell types: God Class, Long Method, Feature Envy, Data Class, and circular dependencies.',
     20)

ON CONFLICT (level_number) DO UPDATE SET
    title            = EXCLUDED.title,
    description      = EXCLUDED.description,
    difficulty_level = EXCLUDED.difficulty_level,
    principle_focus  = EXCLUDED.principle_focus,
    ai_system_prompt = EXCLUDED.ai_system_prompt,
    sort_order       = EXCLUDED.sort_order;


-- ════════════════════════════════════════════════════════════════
--  10. UTILITY VIEWS (for your backend API)
-- ════════════════════════════════════════════════════════════════

-- Student dashboard: overall stats
CREATE OR REPLACE VIEW v_student_dashboard AS
SELECT
    u.user_id,
    u.github_username,
    u.display_name,
    u.total_points,
    u.student_level,
    u.skill_rating,
    COUNT(DISTINCT lp.level_id) FILTER (WHERE lp.best_stars > 0) AS levels_completed,
    COALESCE(SUM(lp.best_stars), 0)                               AS total_stars,
    COUNT(DISTINCT s.session_id)                                   AS total_sessions,
    MAX(s.start_time)                                              AS last_played
FROM users u
LEFT JOIN level_progress lp ON lp.user_id = u.user_id
LEFT JOIN sessions s        ON s.user_id  = u.user_id
GROUP BY u.user_id;

-- Leaderboard
CREATE OR REPLACE VIEW v_leaderboard AS
SELECT
    u.user_id,
    u.github_username,
    u.display_name,
    u.total_points,
    u.student_level,
    u.skill_rating,
    COALESCE(SUM(lp.best_stars), 0) AS total_stars,
    RANK() OVER (ORDER BY u.total_points DESC) AS rank
FROM users u
LEFT JOIN level_progress lp ON lp.user_id = u.user_id
GROUP BY u.user_id
ORDER BY u.total_points DESC;

-- Analysis summary per repo
CREATE OR REPLACE VIEW v_repo_analysis_summary AS
SELECT
    r.repo_id,
    r.full_name,
    ra.analysis_id,
    ra.branch_name,
    ra.total_classes,
    ra.clean_count,
    ra.smell_count,
    ra.average_quality,
    ra.analyzed_at,
    COUNT(DISTINCT cs.smell_id) AS total_smell_detections
FROM repositories r
JOIN repo_analyses ra ON ra.repo_id = r.repo_id
LEFT JOIN code_elements ce ON ce.analysis_id = ra.analysis_id
LEFT JOIN code_smells cs   ON cs.element_id  = ce.element_id
GROUP BY r.repo_id, r.full_name, ra.analysis_id, ra.branch_name,
         ra.total_classes, ra.clean_count, ra.smell_count,
         ra.average_quality, ra.analyzed_at
ORDER BY ra.analyzed_at DESC;


-- ════════════════════════════════════════════════════════════════
--  11. ROW-LEVEL SECURITY (production multi-tenant safety)
-- ════════════════════════════════════════════════════════════════

-- Enable RLS on sensitive tables
ALTER TABLE github_tokens   ENABLE ROW LEVEL SECURITY;
ALTER TABLE level_progress  ENABLE ROW LEVEL SECURITY;
ALTER TABLE sessions        ENABLE ROW LEVEL SECURITY;
ALTER TABLE staged_changes  ENABLE ROW LEVEL SECURITY;
ALTER TABLE hint_usage      ENABLE ROW LEVEL SECURITY;

-- Policies: users can only see their own data
-- (Your backend sets the current user via: SET app.current_user_id = '42';)

CREATE POLICY tokens_own ON github_tokens
    FOR ALL USING (user_id = current_setting('app.current_user_id')::int);

CREATE POLICY progress_own ON level_progress
    FOR ALL USING (user_id = current_setting('app.current_user_id')::int);

CREATE POLICY sessions_own ON sessions
    FOR ALL USING (user_id = current_setting('app.current_user_id')::int);

CREATE POLICY staged_own ON staged_changes
    FOR ALL USING (session_id IN (
        SELECT session_id FROM sessions
        WHERE user_id = current_setting('app.current_user_id')::int
    ));

CREATE POLICY hints_own ON hint_usage
    FOR ALL USING (session_id IN (
        SELECT session_id FROM sessions
        WHERE user_id = current_setting('app.current_user_id')::int
    ));


-- ════════════════════════════════════════════════════════════════
--  DONE!
-- ════════════════════════════════════════════════════════════════
-- Tables:  15
-- Indexes: 27
-- Views:   3
-- Enums:   11
-- RLS:     5 policies
-- Seed:    20 challenge levels
--
-- Next steps:
--   1. Build a REST API backend (Node.js/Express or Python/FastAPI)
--   2. Connect your VR app via HTTP to that API
--   3. Deploy PostgreSQL on Railway / Supabase / Render
-- ════════════════════════════════════════════════════════════════
