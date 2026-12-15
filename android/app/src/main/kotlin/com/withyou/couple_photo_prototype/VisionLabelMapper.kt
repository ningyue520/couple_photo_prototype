package com.withyou.couple_photo_prototype

/**
 * 端侧离线智能识图纯逻辑映射与隐私路径守卫（零 Android 依赖，支持 JVM 单测直接验证）。
 *
 * 与 Dart 侧 `lib/models/vision_cluster_model.dart` 中的 `VisionCategory.storageKey` 100% 字节级对齐：
 * - `couple`  : 双人合照（faceCount >= 2）
 * - `scenery` : 山海风景
 * - `food`    : 美食甜点
 * - `night`   : 夜景星光
 * - `pet`     : 萌宠时刻
 * - `flower`  : 鲜花植物
 * - `city`    : 建筑街拍
 * - `travel`  : 旅途雪景
 */
object VisionLabelMapper {
    const val TAG_COUPLE = "couple"
    const val TAG_SCENERY = "scenery"
    const val TAG_FOOD = "food"
    const val TAG_NIGHT = "night"
    const val TAG_PET = "pet"
    const val TAG_FLOWER = "flower"
    const val TAG_CITY = "city"
    const val TAG_TRAVEL = "travel"

    const val DEFAULT_CONFIDENCE_THRESHOLD = 0.60f
    const val MAX_TAGS_PER_PHOTO = 4

    data class RawLabel(
        val text: String,
        val confidence: Float,
    )

    data class FaceBox(
        val left: Int,
        val top: Int,
        val right: Int,
        val bottom: Int,
    )

    data class FaceFocusAnchor(
        val focusX: Double,
        val focusY: Double,
    )

    private val FINE_LABEL_RULES = buildMap<String, List<String>> {
        fun register(labels: String, keywords: String) {
            val words = keywords.split(' ')
            labels.split('|').forEach { put(it, words) }
        }
        register("fireworks|firework", "烟花 烟火")
        register("sunset|dusk", "日落 晚霞")
        register("sunrise|dawn", "日出 朝霞")
        register("beach|seaside|coast", "海边 沙滩")
        register("wave|waves|ocean", "海浪 大海")
        register("cat|kitten", "猫咪 小猫")
        register("dog|puppy", "小狗 修勾 狗狗")
        register("cake|dessert", "蛋糕 甜品")
        register("coffee|latte|espresso", "咖啡 拿铁")
        register("milk tea|bubble tea", "奶茶")
        register("sakura|cherry blossom", "樱花")
        register("rose|bouquet", "玫瑰 花束")
        register("snow|snowfall", "雪景 初雪")
        register("star|stars|galaxy|milky way", "星空 银河")
        register("moon", "月亮")
        register("neon|neon light", "霓虹")
        register("candle|candlelight", "烛光")
        register("campfire|bonfire", "篝火")
        register("amusement park|ferris wheel", "游乐园 摩天轮")
        register("camping|tent", "露营 帐篷")
        register("train|railway", "高铁 火车")
        register("airplane|aircraft|aeroplane", "飞机 航班")
        register("bookstore|library", "书店 图书馆")
        register("museum", "博物馆")
        register("wedding|bride", "婚礼")
        register("hot spring", "温泉")
        register("strawberry", "草莓")
        register("hot pot", "火锅")
        register("ice cream", "冰淇淋")
        register("bridge", "桥")
        register("castle", "城堡")
        register("lantern", "灯笼")
        register("rainbow", "彩虹")
        register("sunflower", "向日葵")
        register("tulip", "郁金香")
        register("forest|woods", "森林")
        register("lake", "湖泊")
        register("mountain|mountain range", "山峰")
        register("balloon", "气球")
        register("bicycle", "自行车")
        register("waterfall", "瀑布")
        register("sand", "沙滩")
        register("sea", "海边 大海")
        register("flower", "鲜花")
        register("sky", "天空")
        register("cloud", "云朵")
        register("pizza", "披萨")
        register("sushi", "寿司")
    }

    fun mapLabelsToFineKeywords(
        labels: List<RawLabel>,
        confidenceThreshold: Float = DEFAULT_CONFIDENCE_THRESHOLD,
    ): List<String> = labels.asSequence()
        .filter { it.confidence.isFinite() && it.confidence >= confidenceThreshold }
        .sortedByDescending { it.confidence }
        .flatMap { FINE_LABEL_RULES[it.text.trim().lowercase()].orEmpty() }
        .distinct()
        .toList()

    val ALL_CLUSTER_KEYS: List<String> = listOf(
        TAG_COUPLE,
        TAG_SCENERY,
        TAG_FOOD,
        TAG_NIGHT,
        TAG_PET,
        TAG_FLOWER,
        TAG_CITY,
        TAG_TRAVEL,
    )

    val CLUSTER_ZH_NAMES: Map<String, String> = mapOf(
        TAG_COUPLE to "双人合照",
        TAG_SCENERY to "山海风景",
        TAG_FOOD to "美食甜点",
        TAG_NIGHT to "夜景星光",
        TAG_PET to "萌宠时刻",
        TAG_FLOWER to "鲜花植物",
        TAG_CITY to "建筑街拍",
        TAG_TRAVEL to "旅途雪景",
    )

    // 精确/关键词映射表（全部小写，覆盖 ML Kit Bundled Image Labeling Base 400+ 常见标签）
    private val EXACT_LABEL_TO_CLUSTER: Map<String, String> = buildMap {
        fun register(cluster: String, vararg labels: String) {
            for (label in labels) {
                put(label.lowercase(), cluster)
            }
        }

        // 山海风景
        register(
            TAG_SCENERY,
            "beach", "ocean", "sea", "coast", "shore", "seashore", "seaside", "wave", "surf",
            "mountain", "mountains", "hill", "highland", "ridge", "summit", "peak", "valley", "canyon", "cliff",
            "lake", "river", "stream", "waterfall", "pond", "water", "waterway", "bay", "island", "lagoon",
            "sunset", "sunrise", "dusk", "dawn", "afterglow", "horizon", "sky", "cloud", "clouds", "rainbow",
            "landscape", "natural landscape", "nature", "scenery", "wilderness", "meadow", "field", "prairie",
            "desert", "dune", "volcano", "forest", "woodland", "jungle", "countryside", "sunlight",
        )

        // 美食甜点
        register(
            TAG_FOOD,
            "food", "dish", "cuisine", "meal", "lunch", "dinner", "breakfast", "brunch", "supper",
            "dessert", "cake", "cupcake", "pastry", "bakery", "baked goods", "bread", "cookie", "biscuit",
            "chocolate", "candy", "sweet", "ice cream", "gelato", "pudding", "pie", "tart", "waffle", "pancake",
            "coffee", "espresso", "latte", "cappuccino", "tea", "milk", "milk tea", "drink", "beverage",
            "juice", "smoothie", "cocktail", "wine", "beer", "champagne", "cup", "coffee cup", "mug",
            "fruit", "berry", "strawberry", "apple", "orange", "banana", "grape", "watermelon", "peach",
            "vegetable", "salad", "soup", "noodle", "noodles", "ramen", "pasta", "pizza", "burger", "hamburger",
            "sandwich", "steak", "meat", "seafood", "sushi", "barbecue", "grill", "hot pot", "dumpling",
            "snack", "fast food", "finger food", "ingredient", "recipe", "cooking", "cuisine",
            "restaurant", "cafe", "dining", "tableware", "plate", "bowl", "fork", "spoon", "chopsticks",
        )

        // 夜景星光
        register(
            TAG_NIGHT,
            "night", "midnight", "evening", "darkness", "nightlife", "nightclub",
            "star", "stars", "starry sky", "galaxy", "milky way", "astronomy", "moon", "moonlight",
            "fireworks", "sparkler", "neon", "neon light", "lantern", "candle", "candlelight",
            "stage", "concert", "crowd", "festival", "christmas lights", "light", "lighting", "glow",
        )

        // 萌宠时刻
        register(
            TAG_PET,
            "pet", "cat", "kitten", "kitty", "felidae", "feline", "tabby",
            "dog", "puppy", "canidae", "canine", "hound", "retriever", "poodle", "corgi", "husky", "shiba",
            "animal", "mammal", "carnivore", "paw", "whiskers", "fur", "snout",
            "rabbit", "bunny", "hamster", "guinea pig", "bird", "parrot", "duck", "swan", "deer", "panda",
            "horse", "pony", "sheep", "goat", "fish", "goldfish", "aquarium", "turtle", "wildlife", "zoo",
        )

        // 鲜花植物
        register(
            TAG_FLOWER,
            "flower", "flowers", "floral", "blossom", "bloom", "petal", "bouquet", "flower arranging",
            "rose", "tulip", "sunflower", "lily", "orchid", "daisy", "cherry blossom", "sakura", "lotus", "lavender",
            "plant", "plants", "flora", "botany", "leaf", "leaves", "foliage", "branch", "twig", "stem",
            "tree", "trees", "palm tree", "pine", "bamboo", "cactus", "succulent", "houseplant", "potted plant",
            "garden", "botanical garden", "park", "grass", "lawn", "shrub", "bush", "herb", "moss", "fern",
        )

        // 建筑街拍
        register(
            TAG_CITY,
            "building", "architecture", "city", "cityscape", "urban", "urban area", "metropolis", "downtown",
            "street", "roadway", "avenue", "alley", "sidewalk", "crosswalk", "intersection", "plaza", "square",
            "skyscraper", "tower", "bridge", "arch", "monument", "landmark", "statue", "fountain",
            "castle", "palace", "temple", "shrine", "church", "cathedral", "pagoda", "pavilion",
            "museum", "gallery", "exhibition", "library", "bookstore", "shop", "store", "boutique", "mall", "market",
            "house", "home", "apartment", "facade", "roof", "window", "door", "balcony", "staircase", "stairs",
            "interior", "room", "hall", "corridor", "wall", "brick", "column", "signage", "billboard",
        )

        // 旅途雪景
        register(
            TAG_TRAVEL,
            "snow", "snowy", "snowfall", "snowflake", "winter", "frost", "ice", "icicle", "glacier", "blizzard",
            "ski", "skiing", "snowboard", "sled", "snowman",
            "travel", "vacation", "tourism", "tourist", "trip", "journey", "adventure", "expedition",
            "train", "railway", "railroad", "subway", "metro", "tram", "station", "platform",
            "airplane", "aircraft", "airliner", "aviation", "airport", "flight", "wing", "runway",
            "car", "automobile", "vehicle", "bus", "van", "motorcycle", "bicycle", "bike", "scooter",
            "road", "highway", "freeway", "expressway", "tunnel", "steering wheel", "windshield",
            "boat", "ship", "ferry", "yacht", "sailboat", "cruise", "harbor", "port", "pier", "dock",
            "luggage", "suitcase", "backpack", "baggage", "passport", "ticket", "map",
            "camping", "camp", "tent", "campfire", "hiking", "trail", "picnic", "amusement park", "ferris wheel",
        )
    }

    // 二级子串兜底匹配（当标签是复合英文短语，如 "iced coffee"、"mountain range"、"street light" 时命中）
    private val SUBSTRING_RULES: List<Pair<String, String>> = listOf(
        "firework" to TAG_NIGHT,
        "starry" to TAG_NIGHT,
        "night" to TAG_NIGHT,
        "neon" to TAG_NIGHT,
        "moon" to TAG_NIGHT,
        "snow" to TAG_TRAVEL,
        "winter" to TAG_TRAVEL,
        "glacier" to TAG_TRAVEL,
        "train" to TAG_TRAVEL,
        "airplane" to TAG_TRAVEL,
        "airport" to TAG_TRAVEL,
        "camping" to TAG_TRAVEL,
        "luggage" to TAG_TRAVEL,
        "suitcase" to TAG_TRAVEL,
        "flower" to TAG_FLOWER,
        "blossom" to TAG_FLOWER,
        "bouquet" to TAG_FLOWER,
        "floral" to TAG_FLOWER,
        "plant" to TAG_FLOWER,
        "garden" to TAG_FLOWER,
        "coffee" to TAG_FOOD,
        "dessert" to TAG_FOOD,
        "cake" to TAG_FOOD,
        "food" to TAG_FOOD,
        "cuisine" to TAG_FOOD,
        "dish" to TAG_FOOD,
        "drink" to TAG_FOOD,
        "bakery" to TAG_FOOD,
        "pastry" to TAG_FOOD,
        "restaurant" to TAG_FOOD,
        "cat" to TAG_PET,
        "dog" to TAG_PET,
        "puppy" to TAG_PET,
        "kitten" to TAG_PET,
        "pet" to TAG_PET,
        "beach" to TAG_SCENERY,
        "ocean" to TAG_SCENERY,
        "mountain" to TAG_SCENERY,
        "sunset" to TAG_SCENERY,
        "sunrise" to TAG_SCENERY,
        "waterfall" to TAG_SCENERY,
        "landscape" to TAG_SCENERY,
        "lake" to TAG_SCENERY,
        "sea" to TAG_SCENERY,
        "sky" to TAG_SCENERY,
        "building" to TAG_CITY,
        "architecture" to TAG_CITY,
        "city" to TAG_CITY,
        "street" to TAG_CITY,
        "urban" to TAG_CITY,
        "tower" to TAG_CITY,
        "bridge" to TAG_CITY,
        "museum" to TAG_CITY,
    )

    /**
     * 将单条英文标签映射至 8 大聚落 key（未命中返回 null）。
     */
    fun mapSingleLabel(rawText: String?): String? {
        val cleaned = rawText?.trim()?.lowercase()?.replace(Regex("\\s+"), " ") ?: return null
        if (cleaned.isEmpty()) return null
        EXACT_LABEL_TO_CLUSTER[cleaned]?.let { return it }
        // 按单词边界或子串兜底匹配，避免 "caterpillar" 误中 "cat" 或 "seafood" 误中 "sea"
        val words = cleaned.split(' ', '-', '_', '/')
        for (word in words) {
            EXACT_LABEL_TO_CLUSTER[word]?.let { return it }
        }
        for ((needle, cluster) in SUBSTRING_RULES) {
            if (needle.length <= 3) {
                if (words.any { it == needle }) return cluster
            } else if (cleaned.contains(needle)) {
                return cluster
            }
        }
        return null
    }

    /**
     * 将 ML Kit 输出标签列表 + 人脸数映射为规范化的 8 大聚落 `autoTags`（英文 storageKey 列表）。
     * - `faceCount >= 2` 强制优先写入 `couple`；
     * - 按置信度倒序映射去重，最多返回 `MAX_TAGS_PER_PHOTO` 个高置信标签。
     */
    fun mapLabelsToClusterTags(
        labels: List<RawLabel>,
        faceCount: Int,
        confidenceThreshold: Float = DEFAULT_CONFIDENCE_THRESHOLD,
    ): List<String> {
        val result = LinkedHashSet<String>()
        if (faceCount >= 2) {
            result.add(TAG_COUPLE)
        }
        val sorted = labels
            .filter { it.confidence.isFinite() && it.confidence >= confidenceThreshold }
            .sortedByDescending { it.confidence }

        for (item in sorted) {
            val mapped = mapSingleLabel(item.text) ?: continue
            result.add(mapped)
            if (result.size >= MAX_TAGS_PER_PHOTO) break
        }
        return result.toList()
    }

    /**
     * 判断路径是否为手机相册 `content://` URI。
     */
    fun isContentUri(rawPath: String?): Boolean {
        val s = rawPath?.trim() ?: return false
        return s.startsWith("content://", ignoreCase = true)
    }

    /**
     * 判断路径是否为 Flutter 内置 `assets/` 示例图片路径。
     */
    fun isFlutterAssetPath(rawPath: String?): Boolean {
        val s = rawPath?.trim() ?: return false
        return s.startsWith("assets/") && !s.contains("..") && !s.contains('\\')
    }

    /**
     * 隐私与路径安全守卫：
     * - 绝对拦截私密暗室路径、密文后缀、回收站路径、路径穿越 `..` 及可疑协议（`http://`/`file://` 等）；
     * - 仅允许：`content://`（系统相册零拷贝扫描）、`assets/`（内置示例图）、以及合法的公开本机文件路径。
     */
    fun isAllowedVisionPath(rawPath: String?): Boolean {
        val trimmed = rawPath?.trim() ?: return false
        if (trimmed.isEmpty() || trimmed.length > 2048) return false
        if (trimmed.contains('\u0000')) return false

        val normalized = trimmed.replace('\\', '/')
        val lower = normalized.lowercase()

        // 严格阻断路径穿越与所有私密暗室/密文/备份事务特征
        if (lower.contains("../") || lower.contains("/..") || lower == "..") return false
        if (lower.contains("/private_vault/") ||
            lower.contains("/vault_media/") ||
            lower.contains("/vault_thumbs/") ||
            lower.contains("vault_state") ||
            lower.contains("vault_header") ||
            lower.contains(".vault_") ||
            lower.contains("restore_tx") ||
            lower.contains("/recycle_bin/") ||
            lower.contains("/trash_media/") ||
            lower.endsWith(".wyv") ||
            lower.endsWith(".wyvm") ||
            lower.endsWith(".enc") ||
            lower.endsWith(".withyou")
        ) {
            return false
        }

        // 1. 允许手机相册 Content URI（严禁非 media/provider 的伪造路径含暗室关键字）
        if (lower.startsWith("content://")) {
            return !lower.contains("fileprovider") || !lower.contains("vault")
        }

        // 2. 允许 Flutter 内置示例资源路径
        if (lower.startsWith("assets/")) {
            return true
        }

        // 3. 拦截网络及其他非法 scheme
        if (lower.contains("://")) {
            return false
        }

        // 4. 允许本地绝对路径（非暗室/非密文，Controller 会对应用私有目录做 canonicalFile 二次收口）
        return normalized.startsWith("/")
    }

    /**
     * 识别手机相册中的截屏照片（用于「扫描今日拍摄」的隐藏截屏开关）。
     */
    fun isScreenshotMedia(
        bucketName: String?,
        displayName: String?,
        relativePath: String? = null,
    ): Boolean {
        val bucket = bucketName?.trim()?.lowercase() ?: ""
        val name = displayName?.trim()?.lowercase() ?: ""
        val rel = relativePath?.trim()?.lowercase() ?: ""

        if (bucket.contains("screenshot") ||
            bucket.contains("screen_shot") ||
            bucket.contains("screen shot") ||
            bucket.contains("screencap") ||
            bucket.contains("截屏") ||
            bucket.contains("屏幕截图") ||
            bucket.contains("截图")
        ) {
            return true
        }
        if (name.startsWith("screenshot") ||
            name.startsWith("screen_shot") ||
            name.startsWith("screencap") ||
            name.startsWith("s_") && name.contains("screenshot") ||
            name.startsWith("截屏") ||
            name.startsWith("屏幕截图")
        ) {
            return true
        }
        if (rel.contains("/screenshots") || rel.startsWith("pictures/screenshots") || rel.contains("截屏")) {
            return true
        }
        return false
    }

    /**
     * 基于所有人脸联合包围盒质心计算归一化人像构图焦点 `(focusX, focusY) ∈ [-1.0, 1.0]`。
     *
     * - X 轴取所有人脸联合包围盒水平中心，确保双人合照并肩居中；
     * - Y 轴相对联合包围盒几何中心向上微移 12%（取 `top + height * 0.38`），保留柔和头顶呼吸感防裁额头；
     * - 坐标越界或图像尺寸无效时安全返回 `null` 或自动钳制至 `[-1.0, 1.0]`。
     */
    fun computeFaceFocusAnchor(
        boxes: List<FaceBox>,
        imageWidth: Int,
        imageHeight: Int,
    ): FaceFocusAnchor? {
        if (boxes.isEmpty() || imageWidth <= 0 || imageHeight <= 0) return null
        var unionLeft = imageWidth.toDouble()
        var unionTop = imageHeight.toDouble()
        var unionRight = 0.0
        var unionBottom = 0.0
        var validCount = 0

        for (box in boxes) {
            val l = box.left.toDouble().coerceIn(0.0, imageWidth.toDouble())
            val t = box.top.toDouble().coerceIn(0.0, imageHeight.toDouble())
            val r = box.right.toDouble().coerceIn(0.0, imageWidth.toDouble())
            val b = box.bottom.toDouble().coerceIn(0.0, imageHeight.toDouble())
            if (r <= l || b <= t) continue
            if (l < unionLeft) unionLeft = l
            if (t < unionTop) unionTop = t
            if (r > unionRight) unionRight = r
            if (b > unionBottom) unionBottom = b
            validCount++
        }
        if (validCount == 0 || unionRight <= unionLeft || unionBottom <= unionTop) return null

        val centerX = (unionLeft + unionRight) * 0.5
        // 相对几何中心向上微移 12%（0.50 -> 0.38），保留头顶呼吸空间
        val centerY = (unionTop + (unionBottom - unionTop) * 0.38).coerceIn(0.0, imageHeight.toDouble())

        val rawFocusX = ((centerX / imageWidth.toDouble()) * 2.0 - 1.0).coerceIn(-1.0, 1.0)
        val rawFocusY = ((centerY / imageHeight.toDouble()) * 2.0 - 1.0).coerceIn(-1.0, 1.0)

        val roundedX = kotlin.math.round(rawFocusX * 10000.0) / 10000.0
        val roundedY = kotlin.math.round(rawFocusY * 10000.0) / 10000.0
        return FaceFocusAnchor(
            focusX = roundedX.coerceIn(-1.0, 1.0),
            focusY = roundedY.coerceIn(-1.0, 1.0),
        )
    }
}
