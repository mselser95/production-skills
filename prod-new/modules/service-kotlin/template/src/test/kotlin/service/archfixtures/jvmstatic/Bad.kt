package service.archfixtures.jvmstatic

/** A planted violation: the rule that names this family must go red on it. */
class Holder {
    companion object {
        @JvmStatic
        fun id(): Int = 1
    }
}

class Second
