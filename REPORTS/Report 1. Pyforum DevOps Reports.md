# Report 1. Project Selection, Local Run, Containerization and CI

**Author:** Viacheslav Rudenko\
**Project:** pyforum (Django + PostgreSQL)\
**Repository:** https://github.com/Gitt-oss-oss/pyforum

## 1. Objective

Choose a project from the list provided, run it locally, find and fix the problems that prevent a clean start, containerize it with Docker and set up continuous integration with automated tests.

## 2. Project Selection

pyforum was chosen. The comparison covered the technology stack, how hard the project is to run, the number of repositories, and risks on the working machine (a Mac with Apple Silicon).

| Project | Stack | Decision and reason |
| --- | --- | --- |
| pyforum | Python, Django, PostgreSQL | **Chosen**: a single repository, simple to run, and plenty of room for DevOps work |
| travelagency | Java, Maven, Tomcat, MySQL | Fallback option; needs its own Docker build |
| Streetcode | .NET 6, SQL Server | Rejected: SQL Server has no native ARM support and would need x86 emulation on Apple Silicon, and the instructions target Windows |
| greencity | Three Java/Node services | Rejected: too complex for a first project |

The pyforum repository had no Dockerfile, docker-compose file or CI. All of these were created during the work.

## 3. Procedure

### 3.1. Local run

1. Forked the repository and ran `git clone`.
2. Created a Python 3.12 virtual environment and installed the dependencies.
3. Found in `settings.py` that the application uses PostgreSQL and reads its connection settings from a `.env` file through `python-decouple`.
4. Created a `.env` file with test values and started PostgreSQL in a Docker container.
5. Applied the migrations and started `python manage.py runserver`. The forum opened at `http://127.0.0.1:8000`.

![Forum on localhost](images/r1-forum-localhost.png)

### 3.2. Containerization

Wrote a `Dockerfile` (Python 3.11-slim, gunicorn), a `.dockerignore` (so that `venv`, `.env` and `.git` do not end up in the image) and a `docker-compose.yml` with two services:

- `db`: PostgreSQL 16 with a data volume and a readiness check.
- `web`: the application, which waits for the database, applies the migrations and starts gunicorn.

Inside Compose the database host is the service name `db`, not `localhost`, so `DB_HOST` is overridden for the `web` service. Everything starts with one command: `docker compose up --build`. The forum opened again at `http://127.0.0.1:8000`, this time served by the container.

![docker compose up, migrations](images/r1-compose-up-1.png)

![docker compose up, gunicorn listening](images/r1-compose-up-2.png)

### 3.3. Continuous integration

Added a GitHub Actions workflow in `.github/workflows/ci.yml`. It runs on every push to `main` and on pull requests:

1. Starts a PostgreSQL 16 service container.
2. Sets up Python 3.11 and installs the dependencies.
3. Creates the `logs` folder.
4. Runs `python manage.py test`.

The tests were first run locally in the container (`docker compose run --rm web python manage.py test`): 7 tests, result `OK`. The workflow on GitHub finished with a green check.

![GitHub Actions run](images/r1-actions-green.png)

## 4. Problems and Solutions

| # | Problem | Cause | Solution |
| --- | --- | --- | --- |
| 1 | `pip install` fails on `psycopg2` (“pg\_config not found”) | The package is built from source and needs `pg_config` | Do not build `psycopg2` from source; the Dockerfile and the CI filter out the `psycopg2==` line and keep `psycopg2-binary` |
| 2 | `psycopg2-binary 2.9.6` does not install | No prebuilt wheel of this version for Python 3.12 on macOS | Used Python 3.11 in Docker and CI, where the wheel exists; for the local run on the Mac a newer psycopg2-binary was installed without the version pin |
| 3 | Python 3.14 was considered too new for the pinned dependencies | The versions in `requirements.txt` (for example Django 4.2.3 and Pillow 10.0.0) are much older than Python 3.14, so compatibility was not expected | Installed Python 3.12 through Homebrew instead of testing 3.14 |
| 4 | The application does not start without `.env` | The repository has no template of the variables | Created `.env` based on the `config(...)` calls in `settings.py` |
| 5 | `FileNotFoundError: logs/django.log` | Git does not store empty folders | Created `logs`; the Dockerfile and the CI run `mkdir -p logs` |
| 6 | `relation authentication_customuser does not exist` | `.gitignore` ignored every `migrations` folder, so a clean clone has none | Ran `makemigrations`, removed the rule from `.gitignore` and committed the migrations |
| 7 | Lines in `.gitignore` merged (`.coveragelogs/`) | The file did not end with a newline | Split the lines |

## 5. Result

- The project starts locally and in containers with one command.
- The repository now contains the migrations, a Dockerfile, a Compose file and a CI workflow.
- Secrets stay in `.env`, which is excluded from Git and from the image.
- All 7 existing tests run automatically on every push.

## 6. Limitations and Next Steps

- The CI did not yet build and publish the Docker image to a registry at this stage; this was done later (see Report 5).
- The passwords in `.env` are test values.
- Django static files are served by gunicorn and should be served by a web server.
- The README of the repository is mostly a template and does not describe the real setup.

## 7. Conclusions

The project went from a clean clone that did not start to a reproducible local and containerized setup with automated tests. Most of the problems came from the environment rather than the code: pinned dependencies, ignored migrations and missing configuration. Each one is recorded above together with its fix.
