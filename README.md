# Dashboard Kaptain Db Schema

The dashboard's PostgreSQL schema migrations, applied by a Prerequisite Job.


## Configuration

| Token                                                            | Default                | Description                                 |
|------------------------------------------------------------------|------------------------|---------------------------------------------|
| `DashboardKaptainDbSchema/DatabaseHost`                          | `dashboard-kaptain-db` | The database's Service                      |
| `DashboardKaptainDbSchema/DatabaseSecretName`                    | `dashboard-kaptain-db` | The Secret holding both users and passwords |
| `DashboardKaptainDbSchema/CpuRequest`                            | `50m`                  | CPU requested by each Job                   |
| `DashboardKaptainDbSchema/Memory`                                | `64Mi`                 | Memory requested, and the limit             |
| `DashboardKaptainDbSchema/EphemeralStorage`                      | `16Mi`                 | Scratch disk requested, and the limit       |
| `DashboardKaptainDbSchema/EnvironmentDockerRegistryAndNamespace` | `ghcr.io/kube-kaptain` | Where the image is pulled from              |

Both Jobs (pre and post) share the same resource settings.
