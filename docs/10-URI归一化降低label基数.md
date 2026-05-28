# 10 - URI 归一化降低 label 基数

## 问题

当 `request_uri` 作为 Prometheus label 时，每个不同的 URL 路径都会创建一个独立的时间序列：

```
nginx_http_response_count_total{request_uri="/api/v1/users/1", ...} 3
nginx_http_response_count_total{request_uri="/api/v1/users/2", ...} 1
nginx_http_response_count_total{request_uri="/api/v1/users/3", ...} 1
nginx_http_response_count_total{request_uri="/.env", ...} 1           ← 扫描
nginx_http_response_count_total{request_uri="/wp-login.php", ...} 1   ← 扫描
nginx_http_response_count_total{request_uri="/admin", ...} 1          ← 扫描
... 无限增长
```

时间序列数 = URL 路径种类数 × 其他 label 组合数。外部扫描器可能探测数千个路径，导致内存持续膨胀。

**根因不是 404 太多，而是 `request_uri` 的基数无上限。**

## 解决方案：利用现有 relabel 机制归一化

exporter 已内置两种机制可以将无限路径映射为有限类别，**不需要修改任何代码**。

---

### 方案 A：whitelist 模式（精确匹配，最安全）

**原理**：列出所有允许的精确路径，不在列表中的一律归为 `"other"`。

**源码逻辑**（`pkg/relabeling/mapping.go:25-31`）：

```go
if r.WhitelistExists {
    if _, ok := r.WhitelistMap[sourceValue]; ok {
        return sourceValue, nil   // 精确匹配 → 返回原值
    }
    return "other", nil           // 不匹配 → 固定返回 "other"
}
```

**配置示例**（YAML）：

```yaml
relabel_configs:
  - target_label: request_uri
    from: request
    split: 2
    separator: ' '
    whitelist:
      - /api/v1/users
      - /api/v1/items
      - /health
      - /login
      - /
```

**效果**：

| 实际请求路径 | label 值 |
|---|---|
| `/api/v1/users` | `/api/v1/users` |
| `/api/v1/users/123` | `other`（不精确匹配） |
| `/health` | `/health` |
| `/.env` | `other` |
| `/wp-login.php` | `other` |

**优点**：基数完全可控（= whitelist 长度 + 1），扫描流量全部归入 `other`。

**缺点**：只支持精确匹配，`/api/v1/users/123` 和 `/api/v1/users` 是不同的值。不支持通配符。

---

### 方案 B：match 模式（正则替换，更灵活）

**原理**：用正则表达式匹配路径模式，替换为归一化值。第一个匹配的规则生效。

**源码逻辑**（`pkg/relabeling/mapping.go:33-42`）：

```go
if len(r.Matches) > 0 {
    replacement := ""
    for i := range r.Matches {
        if r.Matches[i].CompiledRegexp.MatchString(sourceValue) {
            replacement = r.Matches[i].CompiledRegexp.ReplaceAllString(sourceValue, r.Matches[i].Replacement)
            break   // 第一个匹配获胜
        }
    }
    sourceValue = replacement   // 无匹配 → 空字符串 ""
}
```

**配置示例**（YAML）：

```yaml
relabel_configs:
  - target_label: request_uri
    from: request
    split: 2
    separator: ' '
    matches:
      - regexp: "^/api/v1/users"
        replacement: "/api/v1/users"
      - regexp: "^/api/v1/items"
        replacement: "/api/v1/items"
      - regexp: "^/health"
        replacement: "/health"
      - regexp: "^/login"
        replacement: "/login"
      # 兜底：所有未匹配的路径归为 "other"
      - regexp: ".*"
        replacement: "other"
```

**等效 HCL 配置**：

```hcl
relabel "request_uri" {
    from = "request"
    split = 2

    match "^/api/v1/users" {
        replacement = "/api/v1/users"
    }
    match "^/api/v1/items" {
        replacement = "/api/v1/items"
    }
    match "^/health" {
        replacement = "/health"
    }
    match "^/login" {
        replacement = "/login"
    }
    # 兜底
    match ".*" {
        replacement = "other"
    }
}
```

**效果**：

| 实际请求路径 | 匹配规则 | label 值 |
|---|---|---|
| `/api/v1/users` | `^/api/v1/users` | `/api/v1/users` |
| `/api/v1/users/123` | `^/api/v1/users` | `/api/v1/users` |
| `/api/v1/users/123/profile` | `^/api/v1/users` | `/api/v1/users` |
| `/health` | `^/health` | `/health` |
| `/.env` | `.*`（兜底） | `other` |
| `/wp-login.php` | `.*`（兜底） | `other` |

**优点**：支持前缀匹配，`/api/v1/users/任意路径` 都归一化为 `/api/v1/users`。

**缺点**：必须显式添加 `.*` 兜底规则，否则未匹配路径的 label 值为空字符串 `""`。

---

## 关键注意事项

### 1. whitelist 和 match 互斥

源码中 whitelist 检查在前（`mapping.go:25`），match 检查在后（`mapping.go:33`）。如果配置了 whitelist，match 规则**永远不会执行**。二者只能选其一。

### 2. match 兜底规则必须放最后

match 规则按顺序匹配，第一个命中的 `break`。兜底的 `.*` 必须放在最后一条，否则会拦截所有路径。

### 3. `ReplaceAllString` 的行为

match 使用的是 Go 的 `regexp.ReplaceAllString`，它替换的是**匹配到的部分**，而非整个字符串。例如：

```
路径:   /api/v1/users/123/profile
正则:   ^/api/v1/users
替换为: /api/v1/users
结果:   /api/v1/users/123/profile  ← 只替换了匹配部分，尾部保留！
```

如果要丢弃尾部，正则应匹配整个字符串：

```yaml
- regexp: "^/api/v1/users.*"      # 匹配整个路径
  replacement: "/api/v1/users"    # 替换为固定值
```

或者更精确：

```yaml
- regexp: "^(/api/v1/users).*$"
  replacement: "$1"
```

### 4. 查询参数

如果 URL 带查询参数（如 `/api/v1/users?page=2`），`split: 2` 从 `$request` 中提取的是 `/api/v1/users?page=2`（包含查询参数）。正则需要考虑这一点：

```yaml
- regexp: "^/api/v1/users(\\?.*)?$"
  replacement: "/api/v1/users"
```

---

## 方案对比

| | whitelist | match + 兜底 |
|---|---|---|
| 匹配方式 | 精确字符串 | 正则表达式 |
| 未知路径处理 | 自动归为 `"other"` | 需显式 `.*` 兜底 |
| `/api/v1/users/123` 归一化 | 不支持（视为未知） | 支持（前缀匹配） |
| 配置复杂度 | 低 | 中 |
| 基数可控性 | 完全可控 | 取决于规则覆盖是否完整 |
| 推荐场景 | 路径种类少且固定 | 路径有动态参数（ID等） |

## 与 exclude-404 的关系

URI 归一化后，扫描产生的所有随机路径都归入 `other`，只增加一个时间序列（`{request_uri="other", status="404"}`），基数问题彻底解决。此时 `--exclude-404` 变为可选——保留它可以进一步减少 `other` 类别的 counter 增长速度，但不再是必需的。
