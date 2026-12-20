# Dashboard Kaptain Db Schema

The dashboard's PostgreSQL schema migrations, applied by a Prerequisite Job.


## Secrets

The root/DDL capable user to log in with and the API user details to create.

| Token                                       | Description                                      |
|---------------------------------------------|--------------------------------------------------|
| `DashboardKaptainDbSchema/DatabaseUser`     | The name of the user that makes schema changes   |
| `DashboardKaptainDbSchema/DatabasePassword` | Its password                                     |
| `DashboardKaptainApi/DatabaseUser`          | The name of the user the api reads and writes as |
| `DashboardKaptainApi/DatabasePassword`      | Its password                                     |

The two users must have different names, this is enforced.


## Changing Users

Changing the API user will result in a new user being automatically created and
the old one being orphaned. Manual clean up of the prior API user is currently
required.

Changing the DDL/schema/root user requires manual intervention up front to
rename the root user or create a new root user before setting the schema user
to the new values.


## Configuration

| Token                                                            | Default                | Description                           |
|------------------------------------------------------------------|------------------------|---------------------------------------|
| `DashboardKaptainDbSchema/DatabaseHost`                          | `dashboard-kaptain-db` | The database's Service                |
| `DashboardKaptainDbSchema/CpuRequest`                            | `50m`                  | CPU requested by each Job             |
| `DashboardKaptainDbSchema/Memory`                                | `64Mi`                 | Memory requested, and the limit       |
| `DashboardKaptainDbSchema/EphemeralStorage`                      | `16Mi`                 | Scratch disk requested, and the limit |
| `DashboardKaptainDbSchema/EnvironmentDockerRegistryAndNamespace` | `ghcr.io/kube-kaptain` | Where the image is pulled from        |

Both Jobs (pre and post) share the same resource settings.
